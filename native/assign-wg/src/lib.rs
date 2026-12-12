//! Assign's in-app WireGuard loopback responder. GPL-3.0-or-later.
//!
//! The official WireGuard app is given a tunnel whose only peer is this responder at
//! 127.0.0.1:51820 with AllowedIPs 10.7.0.1/32. Packets the iPhone sends to 10.7.0.1 arrive here
//! encrypted; we decrypt them, swap the source and destination addresses and send them back. They
//! re-enter the iPhone's network stack as if they came from 10.7.0.1, so lockdownd / RemotePairing
//! on this iPhone answer Assign's own connections to 10.7.0.1.
//!
//! Swapping two addresses leaves the IPv4 header checksum and the TCP/UDP pseudo-header checksums
//! unchanged (one's-complement sums are order independent), so no checksum needs fixing.
//!
//! Implements the responder half of WireGuard's Noise_IKpsk2 handshake and transport messages from
//! the WireGuard whitepaper (no pre-shared key, no cookies: we only ever talk to loopback).

use std::net::{SocketAddr, UdpSocket};
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicI64, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use blake2::digest::{Mac, Update, FixedOutput};
use blake2::{Blake2s256, Blake2sMac, Digest};
use chacha20poly1305::aead::{AeadInPlace, KeyInit};
use chacha20poly1305::{ChaCha20Poly1305, Key, Nonce, Tag};
use hmac::SimpleHmac;
use rand_core::{OsRng, RngCore};
use x25519_dalek::{PublicKey, StaticSecret};

const CONSTRUCTION: &[u8] = b"Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s";
const IDENTIFIER: &[u8] = b"WireGuard v1 zx2c4 Jason@zx2c4.com";
const LABEL_MAC1: &[u8] = b"mac1----";
const INIT_LEN: usize = 148;
const MAX_SESSIONS: usize = 4;

fn hash(parts: &[&[u8]]) -> [u8; 32] {
    let mut h = Blake2s256::new();
    for p in parts {
        Digest::update(&mut h, p);
    }
    h.finalize().into()
}

fn hmac(key: &[u8], parts: &[&[u8]]) -> [u8; 32] {
    let mut m = <SimpleHmac<Blake2s256> as Mac>::new_from_slice(key).expect("hmac key");
    for p in parts {
        Mac::update(&mut m, p);
    }
    m.finalize().into_bytes().into()
}

fn kdf<const N: usize>(key: &[u8; 32], input: &[u8]) -> [[u8; 32]; N] {
    let t0 = hmac(key, &[input]);
    let mut out = [[0u8; 32]; N];
    let mut prev: Vec<u8> = Vec::new();
    for i in 0..N {
        let ctr = [(i + 1) as u8];
        let t = hmac(&t0, &[&prev, &ctr]);
        out[i] = t;
        prev = t.to_vec();
    }
    out
}

fn mac1(key: &[u8; 32], msg: &[u8]) -> [u8; 16] {
    let mut m = Blake2sMac::<blake2::digest::consts::U16>::new_with_salt_and_personal(key, &[], &[]).expect("mac key");
    Update::update(&mut m, msg);
    m.finalize_fixed().into()
}

fn nonce(counter: u64) -> Nonce {
    let mut n = [0u8; 12];
    n[4..].copy_from_slice(&counter.to_le_bytes());
    *Nonce::from_slice(&n)
}

fn seal(key: &[u8; 32], counter: u64, plain: &[u8], aad: &[u8]) -> Vec<u8> {
    let c = ChaCha20Poly1305::new(Key::from_slice(key));
    let mut buf = plain.to_vec();
    let tag = c.encrypt_in_place_detached(&nonce(counter), aad, &mut buf).expect("seal");
    buf.extend_from_slice(&tag);
    buf
}

fn open(key: &[u8; 32], counter: u64, sealed: &[u8], aad: &[u8]) -> Option<Vec<u8>> {
    if sealed.len() < 16 {
        return None;
    }
    let c = ChaCha20Poly1305::new(Key::from_slice(key));
    let (body, tag) = sealed.split_at(sealed.len() - 16);
    let mut buf = body.to_vec();
    c.decrypt_in_place_detached(&nonce(counter), aad, &mut buf, Tag::from_slice(tag)).ok()?;
    Some(buf)
}

fn dh(secret: &StaticSecret, public: &[u8; 32]) -> Option<[u8; 32]> {
    let shared = secret.diffie_hellman(&PublicKey::from(*public));
    let bytes = shared.to_bytes();
    if bytes.iter().all(|b| *b == 0) {
        None
    } else {
        Some(bytes)
    }
}

struct Session {
    local_index: u32,
    remote_index: u32,
    send_key: [u8; 32],
    recv_key: [u8; 32],
    send_counter: u64,
}

/// One responder identity talking to one peer (the WireGuard app).
pub struct Responder {
    static_secret: StaticSecret,
    static_public: [u8; 32],
    peer_public: [u8; 32],
    mac1_key: [u8; 32],
    last_timestamp: [u8; 12],
    sessions: Vec<Session>,
}

pub enum Outcome {
    Send(Vec<u8>),
    Nothing,
    Drop,
}

impl Responder {
    pub fn new(private_key: [u8; 32], peer_public: [u8; 32]) -> Self {
        let static_secret = StaticSecret::from(private_key);
        let static_public = PublicKey::from(&static_secret).to_bytes();
        let mac1_key = hash(&[LABEL_MAC1, &static_public]);
        Responder { static_secret, static_public, peer_public, mac1_key, last_timestamp: [0; 12], sessions: Vec::new() }
    }

    pub fn same_keys(&self, private_key: &[u8; 32], peer_public: &[u8; 32]) -> bool {
        self.static_secret.to_bytes() == *private_key && self.peer_public == *peer_public
    }

    pub fn handle(&mut self, datagram: &[u8]) -> Outcome {
        if datagram.len() < 4 || datagram[1..4] != [0, 0, 0] {
            return Outcome::Drop;
        }
        match datagram[0] {
            1 if datagram.len() == INIT_LEN => self.initiation(datagram).map(Outcome::Send).unwrap_or(Outcome::Drop),
            4 if datagram.len() >= 32 => self.transport(datagram),
            _ => Outcome::Drop,
        }
    }

    fn initiation(&mut self, msg: &[u8]) -> Option<Vec<u8>> {
        if mac1(&self.mac1_key, &msg[..116]) != msg[116..132] {
            return None;
        }
        let sender = u32::from_le_bytes(msg[4..8].try_into().ok()?);
        let e_i: [u8; 32] = msg[8..40].try_into().ok()?;
        let enc_static = &msg[40..88];
        let enc_time = &msg[88..116];

        let mut c = hash(&[CONSTRUCTION]);
        let mut h = hash(&[&c, IDENTIFIER]);
        h = hash(&[&h, &self.static_public]);
        c = kdf::<1>(&c, &e_i)[0];
        h = hash(&[&h, &e_i]);
        let [c1, k1] = kdf::<2>(&c, &dh(&self.static_secret, &e_i)?);
        c = c1;
        let s_i = open(&k1, 0, enc_static, &h)?;
        if s_i.as_slice() != self.peer_public {
            return None;
        }
        h = hash(&[&h, enc_static]);
        let [c2, k2] = kdf::<2>(&c, &dh(&self.static_secret, &self.peer_public)?);
        c = c2;
        let ts = open(&k2, 0, enc_time, &h)?;
        let ts: [u8; 12] = ts.as_slice().try_into().ok()?;
        if ts <= self.last_timestamp {
            return None; // replayed initiation
        }
        h = hash(&[&h, enc_time]);

        // Response.
        let e_r = StaticSecret::random_from_rng(OsRng);
        let e_r_pub = PublicKey::from(&e_r).to_bytes();
        let local_index = OsRng.next_u32();
        c = kdf::<1>(&c, &e_r_pub)[0];
        h = hash(&[&h, &e_r_pub]);
        c = kdf::<1>(&c, &dh(&e_r, &e_i)?)[0];
        c = kdf::<1>(&c, &dh(&e_r, &self.peer_public)?)[0];
        let [c3, t, k3] = kdf::<3>(&c, &[0u8; 32]);
        c = c3;
        h = hash(&[&h, &t]);
        let empty = seal(&k3, 0, &[], &h);

        let mut out = Vec::with_capacity(92);
        out.extend_from_slice(&[2, 0, 0, 0]);
        out.extend_from_slice(&local_index.to_le_bytes());
        out.extend_from_slice(&sender.to_le_bytes());
        out.extend_from_slice(&e_r_pub);
        out.extend_from_slice(&empty);
        let peer_mac1_key = hash(&[LABEL_MAC1, &self.peer_public]);
        let m = mac1(&peer_mac1_key, &out);
        out.extend_from_slice(&m);
        out.extend_from_slice(&[0u8; 16]);

        let [recv_key, send_key] = kdf::<2>(&c, &[]);
        self.last_timestamp = ts;
        self.sessions.insert(0, Session { local_index, remote_index: sender, send_key, recv_key, send_counter: 0 });
        self.sessions.truncate(MAX_SESSIONS);
        Some(out)
    }

    fn transport(&mut self, msg: &[u8]) -> Outcome {
        let idx = u32::from_le_bytes(msg[4..8].try_into().unwrap());
        let counter = u64::from_le_bytes(msg[8..16].try_into().unwrap());
        let Some(s) = self.sessions.iter_mut().find(|s| s.local_index == idx) else { return Outcome::Drop };
        let Some(mut pkt) = open(&s.recv_key, counter, &msg[16..], &[]) else { return Outcome::Drop };
        if pkt.is_empty() {
            return Outcome::Nothing; // keepalive
        }
        if !reflect(&mut pkt) {
            return Outcome::Drop;
        }
        while pkt.len() % 16 != 0 {
            pkt.push(0);
        }
        let n = s.send_counter;
        s.send_counter += 1;
        let mut out = Vec::with_capacity(16 + pkt.len() + 16);
        out.extend_from_slice(&[4, 0, 0, 0]);
        out.extend_from_slice(&s.remote_index.to_le_bytes());
        out.extend_from_slice(&n.to_le_bytes());
        out.extend_from_slice(&seal(&s.send_key, n, &pkt, &[]));
        Outcome::Send(out)
    }
}

/// Trims WireGuard padding and swaps source/destination. Returns false for anything that isn't IP.
pub fn reflect(pkt: &mut Vec<u8>) -> bool {
    match pkt.first().map(|b| b >> 4) {
        Some(4) if pkt.len() >= 20 => {
            let len = u16::from_be_bytes([pkt[2], pkt[3]]) as usize;
            if len < 20 || len > pkt.len() {
                return false;
            }
            pkt.truncate(len);
            for i in 0..4 {
                pkt.swap(12 + i, 16 + i);
            }
            true
        }
        Some(6) if pkt.len() >= 40 => {
            let len = 40 + u16::from_be_bytes([pkt[4], pkt[5]]) as usize;
            if len > pkt.len() {
                return false;
            }
            pkt.truncate(len);
            for i in 0..16 {
                pkt.swap(8 + i, 24 + i);
            }
            true
        }
        _ => false,
    }
}

// MARK: - Background thread and C API

static RUNNING: AtomicBool = AtomicBool::new(false);
static HANDSHAKES: AtomicU64 = AtomicU64::new(0);
static LAST_HANDSHAKE: AtomicI64 = AtomicI64::new(0);
static LAST_PACKET: AtomicI64 = AtomicI64::new(0);
static REFLECTED: AtomicU64 = AtomicU64::new(0);
static DROPPED: AtomicU64 = AtomicU64::new(0);
static LAST_ERROR: AtomicI32 = AtomicI32::new(0);

struct Worker {
    stop: Arc<AtomicBool>,
    port: u16,
}

static STATE: Mutex<Option<Arc<Mutex<Responder>>>> = Mutex::new(None);
static WORKER: Mutex<Option<Worker>> = Mutex::new(None);

fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

fn run(sock: UdpSocket, responder: Arc<Mutex<Responder>>, stop: Arc<AtomicBool>) {
    let mut buf = vec![0u8; 65535];
    while !stop.load(Ordering::Relaxed) {
        match sock.recv_from(&mut buf) {
            Ok((n, from)) => {
                if !from.ip().is_loopback() {
                    continue;
                }
                let is_init = n == INIT_LEN && buf[0] == 1;
                let outcome = responder.lock().map(|mut r| r.handle(&buf[..n]));
                match outcome {
                    Ok(Outcome::Send(out)) => {
                        LAST_PACKET.store(now(), Ordering::Relaxed);
                        if is_init {
                            HANDSHAKES.fetch_add(1, Ordering::Relaxed);
                            LAST_HANDSHAKE.store(now(), Ordering::Relaxed);
                        } else {
                            REFLECTED.fetch_add(1, Ordering::Relaxed);
                        }
                        let _ = sock.send_to(&out, from);
                    }
                    Ok(Outcome::Nothing) => {
                        LAST_PACKET.store(now(), Ordering::Relaxed);
                    }
                    _ => {
                        DROPPED.fetch_add(1, Ordering::Relaxed);
                    }
                }
            }
            Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut | std::io::ErrorKind::Interrupted) => {}
            Err(e) => {
                // iOS can invalidate sockets of a suspended app. Exit; Assign restarts us.
                LAST_ERROR.store(-e.raw_os_error().unwrap_or(5), Ordering::Relaxed);
                break;
            }
        }
    }
    if !stop.load(Ordering::Relaxed) {
        RUNNING.store(false, Ordering::SeqCst);
    }
}

fn _addr_unused(_: SocketAddr) {}

/// Starts the responder (idempotent). Exposed for tests and the C API.
pub fn start(port: u16, private_key: [u8; 32], peer_public: [u8; 32]) -> i32 {
    let mut worker = WORKER.lock().unwrap();
    let responder = {
        let mut state = STATE.lock().unwrap();
        match state.as_ref() {
            Some(r) if r.lock().unwrap().same_keys(&private_key, &peer_public) => r.clone(),
            _ => {
                let r = Arc::new(Mutex::new(Responder::new(private_key, peer_public)));
                *state = Some(r.clone());
                if let Some(w) = worker.take() {
                    w.stop.store(true, Ordering::SeqCst);
                }
                r
            }
        }
    };
    if RUNNING.load(Ordering::SeqCst) {
        if let Some(w) = worker.as_ref() {
            if w.port == port {
                return 0;
            }
        }
    }
    if let Some(w) = worker.take() {
        w.stop.store(true, Ordering::SeqCst);
    }
    // The old thread may still hold the port for up to one read timeout.
    let mut sock = None;
    let mut err = 0;
    for _ in 0..10 {
        match UdpSocket::bind(("127.0.0.1", port)) {
            Ok(s) => {
                sock = Some(s);
                break;
            }
            Err(e) => {
                err = -e.raw_os_error().unwrap_or(5);
                std::thread::sleep(Duration::from_millis(60));
            }
        }
    }
    let Some(sock) = sock else {
        RUNNING.store(false, Ordering::SeqCst);
        LAST_ERROR.store(err, Ordering::Relaxed);
        return err;
    };
    let _ = sock.set_read_timeout(Some(Duration::from_millis(250)));
    let stop = Arc::new(AtomicBool::new(false));
    RUNNING.store(true, Ordering::SeqCst);
    LAST_ERROR.store(0, Ordering::Relaxed);
    let s2 = stop.clone();
    let spawned = std::thread::Builder::new()
        .name("assign-wg".into())
        .spawn(move || run(sock, responder, s2))
        .is_ok();
    if !spawned {
        RUNNING.store(false, Ordering::SeqCst);
        return -12;
    }
    *worker = Some(Worker { stop, port });
    0
}

pub fn stop() {
    if let Some(w) = WORKER.lock().unwrap().take() {
        w.stop.store(true, Ordering::SeqCst);
    }
    RUNNING.store(false, Ordering::SeqCst);
}

#[repr(C)]
pub struct AssignWgStats {
    pub running: u8,
    pub handshakes: u64,
    pub last_handshake_unix: i64,
    pub last_packet_unix: i64,
    pub packets_reflected: u64,
    pub packets_dropped: u64,
    pub last_error: i32,
}

/// # Safety
/// Both key pointers must point to 32 readable bytes.
#[no_mangle]
pub unsafe extern "C" fn assign_wg_start(port: u16, private_key: *const u8, peer_public_key: *const u8) -> i32 {
    if private_key.is_null() || peer_public_key.is_null() {
        return -22;
    }
    let mut k = [0u8; 32];
    let mut p = [0u8; 32];
    k.copy_from_slice(std::slice::from_raw_parts(private_key, 32));
    p.copy_from_slice(std::slice::from_raw_parts(peer_public_key, 32));
    std::panic::catch_unwind(|| start(port, k, p)).unwrap_or(-5)
}

#[no_mangle]
pub extern "C" fn assign_wg_stop() {
    let _ = std::panic::catch_unwind(stop);
}

/// # Safety
/// The out pointer must point to a writable AssignWgStats.
#[no_mangle]
pub unsafe extern "C" fn assign_wg_stats(out: *mut AssignWgStats) {
    if out.is_null() {
        return;
    }
    *out = AssignWgStats {
        running: RUNNING.load(Ordering::SeqCst) as u8,
        handshakes: HANDSHAKES.load(Ordering::Relaxed),
        last_handshake_unix: LAST_HANDSHAKE.load(Ordering::Relaxed),
        last_packet_unix: LAST_PACKET.load(Ordering::Relaxed),
        packets_reflected: REFLECTED.load(Ordering::Relaxed),
        packets_dropped: DROPPED.load(Ordering::Relaxed),
        last_error: LAST_ERROR.load(Ordering::Relaxed),
    };
}
