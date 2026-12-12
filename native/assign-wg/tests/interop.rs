//! Interop test: Cloudflare's boringtun plays the WireGuard app (initiator) against our responder
//! over a real UDP socket on 127.0.0.1, with two separate handshakes.

use boringtun::noise::{Tunn, TunnResult};
use boringtun::x25519::{PublicKey, StaticSecret};
use std::net::UdpSocket;
use std::time::Duration;

fn ipv4_tcp_syn() -> Vec<u8> {
    // 10.7.0.10:50000 -> 10.7.0.1:62078 SYN, checksums filled in.
    let mut p = vec![0x45, 0, 0, 40, 0x12, 0x34, 0x40, 0, 64, 6, 0, 0, 10, 7, 0, 10, 10, 7, 0, 1];
    let tcp = [0xc3, 0x50, 0xf2, 0x7e, 0, 0, 0, 1, 0, 0, 0, 0, 0x50, 0x02, 0xff, 0xff, 0, 0, 0, 0];
    p.extend_from_slice(&tcp);
    let ck = checksum(&p[..20], 0);
    p[10..12].copy_from_slice(&ck.to_be_bytes());
    let mut pseudo = Vec::new();
    pseudo.extend_from_slice(&p[12..20]);
    pseudo.extend_from_slice(&[0, 6, 0, 20]);
    let tck = checksum(&p[20..], sum(&pseudo));
    p[36..38].copy_from_slice(&tck.to_be_bytes());
    p
}
fn sum(d: &[u8]) -> u32 {
    d.chunks(2).map(|c| u32::from(c[0]) << 8 | u32::from(*c.get(1).unwrap_or(&0))).sum()
}
fn checksum(d: &[u8], init: u32) -> u16 {
    let mut s = init + sum(d);
    while s > 0xffff { s = (s & 0xffff) + (s >> 16); }
    !(s as u16)
}

#[test]
fn boringtun_initiator_gets_reflected_packets() {
    let mut rng = rand_core::OsRng;
    let server = StaticSecret::random_from_rng(&mut rng);
    let client = StaticSecret::random_from_rng(&mut rng);
    let server_pub = PublicKey::from(&server);
    let client_pub = PublicKey::from(&client);

    assert_eq!(assign_wg::start(51999, server.to_bytes(), client_pub.to_bytes()), 0);
    assert_eq!(assign_wg::start(51999, server.to_bytes(), client_pub.to_bytes()), 0, "idempotent");

    let sock = UdpSocket::bind("127.0.0.1:0").unwrap();
    sock.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
    sock.connect("127.0.0.1:51999").unwrap();
    let mut buf = vec![0u8; 2048];
    let mut rbuf = vec![0u8; 2048];

    for round in 0..2 {
        std::thread::sleep(Duration::from_millis(20));
        let mut tunn = Tunn::new(client.clone(), server_pub, None, Some(25), round as u32 + 1, None).unwrap();
        let syn = ipv4_tcp_syn();
        match tunn.encapsulate(&syn, &mut buf) {
            TunnResult::WriteToNetwork(p) => { sock.send(p).unwrap(); }
            _ => panic!("expected handshake initiation"),
        }
        let n = sock.recv(&mut rbuf).unwrap();
        let mut sent_data = false;
        match tunn.decapsulate(None, &rbuf[..n], &mut buf) {
            TunnResult::WriteToNetwork(p) => { sock.send(p).unwrap(); sent_data = true; }
            TunnResult::Done => {}
            TunnResult::Err(e) => panic!("handshake failed: {:?}", e),
            _ => panic!("unexpected"),
        }
        loop {
            match tunn.decapsulate(None, &[], &mut buf) {
                TunnResult::WriteToNetwork(p) => { sock.send(p).unwrap(); sent_data = true; }
                _ => break,
            }
        }
        assert!(sent_data, "queued packet flushed");
        let n = sock.recv(&mut rbuf).unwrap();
        match tunn.decapsulate(None, &rbuf[..n], &mut buf) {
            TunnResult::WriteToTunnelV4(p, src) => {
                assert_eq!(src.octets(), [10, 7, 0, 1], "comes back from 10.7.0.1 (round {round})");
                assert_eq!(&p[16..20], &[10, 7, 0, 10]);
                assert_eq!(checksum(&p[..20], 0), 0, "IP checksum still valid");
                let mut pseudo = Vec::new();
                pseudo.extend_from_slice(&p[12..20]);
                pseudo.extend_from_slice(&[0, 6, 0, 20]);
                assert_eq!(checksum(&p[20..40], sum(&pseudo)), 0, "TCP checksum still valid");
                assert_eq!(p.len(), 40);
            }
            TunnResult::Err(e) => panic!("reflect failed: {:?}", e),
            _ => panic!("expected reflected IPv4 packet"),
        }
        if let TunnResult::WriteToNetwork(p) = tunn.encapsulate(&[], &mut buf) { sock.send(p).unwrap(); }
    }
    std::thread::sleep(Duration::from_millis(50));
    let mut st = std::mem::MaybeUninit::<assign_wg::AssignWgStats>::uninit();
    unsafe { assign_wg::assign_wg_stats(st.as_mut_ptr()) };
    let st = unsafe { st.assume_init() };
    assert_eq!(st.running, 1);
    assert_eq!(st.handshakes, 2);
    assert_eq!(st.packets_reflected, 2);
    assign_wg::stop();
}
