//! Assign Installer
//! Copyright (C) 2026 geegeekoby. Licensed under the GNU GPL v3 (see /LICENSE).
//!
//! Puts Assign on an iPhone over USB with the user's own (free or paid) Apple ID:
//! detect -> pair -> Apple ID sign-in (2FA, anisette) -> register device / App ID /
//! profile -> sign -> install -> drop a pairing file into Assign's Documents so the
//! app can refresh itself over its loopback VPN.
//!
//! Built on isideload (MIT, nab138) and idevice (MIT, jkcoxson). isideload's crypto was
//! itself written with Impactor (MIT/MPL-2.0, claration) as a reference. No AltStore,
//! SideStore, AltServer, AltSign, minimuxer, em_proxy or LiveContainer code is used.

use idevice::{
    IdeviceService,
    house_arrest::HouseArrestClient,
    lockdown::LockdownClient,
    usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection, UsbmuxdDevice},
};
use isideload::{
    anisette::remote_v3::RemoteV3AnisetteProvider,
    auth::apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse},
    dev::{certificates::DevelopmentCertificate, developer_session::DeveloperSession, teams::DeveloperTeam},
    sideload::{SideloaderBuilder, TeamSelection, builder::MaxCertsBehavior},
    util::{callbacks::ExtensionsBehaviorCallbackBox, fs_storage::FsStorage},
};
use std::io::{self, Write};
use std::path::PathBuf;

const DEFAULT_IPA_URL: &str = "https://github.com/geegeekoby/Signer/releases/download/installer/Assign.ipa";
const ASSIGN_BUNDLE_ID: &str = "com.geegeekoby.assign";
/// Same name and place the Assign app reads (HeartbeatManager.pairingFile(): Documents/pairingFile.plist).
const PAIRING_FILE_IN_APP: &str = "/Documents/pairingFile.plist";
/// Small JSON file with this iPhone's UDID (and name/model/iOS version when readable), so Assign
/// knows the device without anyone typing the UDID. Read by DeviceUDID in the app.
const DEVICE_INFO_IN_APP: &str = "/Documents/device.json";
/// RemotePairing record (Assign reads Documents/rpPairingFile.plist; HeartbeatManager.rpPairingFile()).
/// iOS 26.4 and later refuse classic lockdown connections that arrive over a VPN (utun) from an
/// address outside the Wi-Fi subnet, so Assign's loopback tunnel gets "Broken pipe" at StartSession.
/// RemotePairing (remotepairingd + RSD tunnel) is still accepted over the loopback VPN.
const RP_PAIRING_FILE_IN_APP: &str = "/Documents/rpPairingFile.plist";
/// Must match the hostname Assign passes to tunnel_create_rppairing ("Assign"); the record's
/// identifier is derived from it.
const RP_HOSTNAME: &str = "Assign";
const LABEL: &str = "AssignInstaller";

type R<T> = Result<T, String>;

fn step(n: u8, text: &str) {
    println!("\n  [{n}/7] {text}");
}
fn note(text: &str) {
    println!("        {text}");
}
fn ask(prompt: &str) -> String {
    print!("        {prompt}");
    let _ = io::stdout().flush();
    let mut s = String::new();
    let _ = io::stdin().read_line(&mut s);
    s.trim().to_string()
}
fn pause_exit(code: i32) -> ! {
    // Keep the console window open when started by double-clicking on Windows.
    if std::env::var_os("ASSIGN_NO_PAUSE").is_none() {
        let _ = ask("Press Enter to close...");
    }
    std::process::exit(code)
}

struct Args {
    ipa: Option<String>,
    apple_id: Option<String>,
    bundle_id: String,
    skip_pairing_file: bool,
}

fn parse_args() -> Args {
    let mut a = Args { ipa: None, apple_id: None, bundle_id: ASSIGN_BUNDLE_ID.into(), skip_pairing_file: false };
    let mut it = std::env::args().skip(1);
    while let Some(x) = it.next() {
        match x.as_str() {
            "--ipa" => a.ipa = it.next(),
            "--apple-id" => a.apple_id = it.next(),
            "--bundle-id" => a.bundle_id = it.next().unwrap_or(a.bundle_id),
            "--no-pairing-file" => a.skip_pairing_file = true,
            "-h" | "--help" => {
                println!("AssignInstaller [--ipa <path or https URL>] [--apple-id <email>] [--bundle-id <id>] [--no-pairing-file]");
                std::process::exit(0);
            }
            other if !other.starts_with('-') && a.ipa.is_none() => a.ipa = Some(other.into()),
            other => {
                eprintln!("Unknown option {other}");
                std::process::exit(2);
            }
        }
    }
    a
}

#[tokio::main]
async fn main() {
    rustls::crypto::ring::default_provider().install_default().ok();
    let _ = isideload::init();
    // Quiet by default; set RUST_LOG=info for detail. Credentials are never logged.
    let _ = tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "warn".into()))
        .try_init();

    println!();
    println!("  ==============================================");
    println!("    Assign Installer {}", env!("CARGO_PKG_VERSION"));
    println!("    Put Assign on your iPhone with your Apple ID");
    println!("  ==============================================");

    let args = parse_args();
    match run(args).await {
        Ok(()) => {
            println!("\n  Done. Assign is on your iPhone.");
            println!("  On the phone: Settings > General > VPN & Device Management > trust your Apple ID,");
            println!("  then open Assign. With a free Apple ID the install lasts 7 days; Assign refreshes");
            println!("  itself before then using the pairing file this installer left in it.");
            pause_exit(0)
        }
        Err(e) => {
            println!("\n  Something went wrong:\n  {e}");
            pause_exit(1)
        }
    }
}

async fn run(args: Args) -> R<()> {
    // 1. Detect iPhone
    step(1, "Looking for your iPhone over USB...");
    let mut mux = UsbmuxdConnection::default().await.map_err(|e| missing_driver_msg(&e.to_string()))?;
    let device = pick_device(&mut mux).await?;
    note(&format!("Found device {}", short(&device.udid)));
    let addr = UsbmuxdAddr::from_env_var().map_err(|e| e.to_string())?;
    let provider = device.to_provider(addr.clone(), LABEL);

    // 2. Pair (Trust This Computer)
    step(2, "Pairing (Trust This Computer)...");
    let pairing = ensure_paired(&addr, &device).await?;
    note("Paired.");
    // Assign talks to lockdownd over its loopback VPN, which the iPhone treats as a network
    // connection. Without wireless lockdown switched on for this pairing, iOS closes those
    // connections straight away (Assign sees "Broken pipe" opening AFC).
    match enable_network_lockdown(&provider, &pairing).await {
        Ok(()) => note("Allowed network connections for this pairing (needed for installs from Assign)."),
        Err(e) => note(&format!("Couldn't switch on network connections ({e}). Installs from Assign may fail; run the installer again.")),
    }
    // iOS 26.4+ only accepts RemotePairing over Assign's loopback VPN. Pair promptlessly over the
    // already-trusted USB link (com.apple.dt.remotepairingdeviced.lockdown) and hand Assign the record.
    let rp_pairing = match make_remote_pairing(&provider).await {
        Ok(b) => {
            note("Made a RemotePairing record (needed on iOS 26.4 and later).");
            Some(b)
        }
        Err(e) => {
            note(&format!("Couldn't make a RemotePairing record ({e}). Fine on iOS 26.3 and older; on newer iOS installs from Assign will fail."));
            None
        }
    };

    // 3. Get the IPA
    let ipa_path = fetch_ipa(args.ipa.as_deref()).await?;

    // 4. Apple ID sign-in
    step(3, "Signing in to Apple (your password goes only to Apple)...");
    let apple_id = match args.apple_id { Some(a) => a, None => ask("Apple ID email: ") };
    if apple_id.is_empty() {
        return Err("No Apple ID entered.".into());
    }
    let password = rpassword::prompt_password("        Password (hidden): ").map_err(|e| e.to_string())?;
    let anisette = RemoteV3AnisetteProvider::default_provider()
        .map_err(|e| format!("Anisette setup failed: {e}"))?
        .set_serial_number("C02000010000".to_string());
    let mut account: AppleAccount = AppleAccount::builder(&apple_id)
        .anisette_provider(anisette)
        .login(&password, two_factor)
        .await
        .map_err(|e| format!("Apple sign-in failed: {e}"))?;
    drop(password);
    note("Signed in.");

    step(4, "Registering this iPhone, the App ID and a profile with Apple...");
    let dev_session = DeveloperSession::from_account(&mut account)
        .await
        .map_err(|e| format!("Couldn't open developer services: {e}"))?;
    let mut sideloader = SideloaderBuilder::<_, ExtensionsBehaviorCallbackBox>::new(dev_session, apple_id.clone())
        .team_selection(TeamSelection::PromptOnce(pick_team))
        .max_certs_behavior(MaxCertsBehavior::Prompt(pick_certs_to_revoke))
        .storage(Box::new(FsStorage::new(data_dir())))
        .machine_name("AssignInstaller".to_string())
        .build();
    let team = sideloader.get_team().await.map_err(|e| format!("Couldn't read your team: {e}"))?;
    note(&format!("Team {}", team.team_id));

    step(5, "Signing Assign and installing it (this takes a minute)...");
    step(6, "Installing on the iPhone - keep it unlocked...");
    sideloader
        .install_app(&provider, ipa_path.clone(), false, None::<fn(f32) -> std::future::Ready<()>>, None)
        .await
        .map_err(|e| install_error_msg(&e.to_string()))?;
    note("Installed.");

    // 7. Pairing file into Assign's container
    step(7, "Giving Assign its pairing file so it can refresh itself...");
    if args.skip_pairing_file {
        note("Skipped (--no-pairing-file).");
    } else {
        let installed_id = format!("{}.{}", args.bundle_id, team.team_id);
        let mut info = device_info(&provider, &pairing, &device.udid).await;
        info.push(("pairing", if rp_pairing.is_some() { "remote".into() } else { "lockdown".into() }));
        info.push(("installer", env!("CARGO_PKG_VERSION").into()));
        match place_pairing_file(&provider, &installed_id, pairing, rp_pairing.as_deref(), &device.udid, &info).await {
            Ok(()) => {
                note(&format!("Saved to {installed_id}{PAIRING_FILE_IN_APP} (with this iPhone's UDID)"));
                if rp_pairing.is_some() {
                    note(&format!("Saved the RemotePairing record to {RP_PAIRING_FILE_IN_APP}"));
                }
            }
            Err(e) => note(&format!("Couldn't place it automatically ({e}). You can import it in Assign instead.")),
        }
    }
    Ok(())
}

/// Where the signing certificate is cached between runs (so re-runs don't make a new one).
fn data_dir() -> PathBuf {
    let base = std::env::var_os("LOCALAPPDATA")
        .or_else(|| std::env::var_os("XDG_DATA_HOME"))
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".local/share")))
        .unwrap_or_else(std::env::temp_dir);
    let dir = base.join("AssignInstaller");
    let _ = std::fs::create_dir_all(&dir);
    dir
}

fn short(udid: &str) -> String {
    if udid.len() > 8 { format!("...{}", &udid[udid.len() - 8..]) } else { udid.into() }
}

fn missing_driver_msg(err: &str) -> String {
    let base = format!("Couldn't reach Apple's device service ({err}).");
    if cfg!(windows) {
        format!("{base}\n  Windows needs Apple's iPhone driver. Install \"Apple Devices\" from the Microsoft Store\n  (or iTunes from apple.com/itunes - not the Store version is fine too), plug the iPhone in,\n  then run this again.")
    } else if cfg!(target_os = "linux") {
        format!("{base}\n  Install and start usbmuxd (e.g. sudo apt install usbmuxd), then run this again.")
    } else {
        base
    }
}

fn install_error_msg(err: &str) -> String {
    let mut m = format!("Install failed: {err}");
    let l = err.to_lowercase();
    if l.contains("developer mode") || l.contains("0xe8008021") {
        m.push_str("\n  Turn on Developer Mode: Settings > Privacy & Security > Developer Mode, restart, then retry.");
    }
    if l.contains("maximum") || l.contains("3 app") || l.contains("limit") {
        m.push_str("\n  Free Apple IDs can have only 3 sideloaded apps at once. Delete one and retry.");
    }
    m
}

async fn pick_device(mux: &mut UsbmuxdConnection) -> R<UsbmuxdDevice> {
    for attempt in 0..30 {
        let devs = mux.get_devices().await.map_err(|e| e.to_string())?;
        let usb: Vec<_> = devs.into_iter().filter(|d| matches!(d.connection_type, Connection::Usb)).collect();
        if let Some(d) = usb.into_iter().next() {
            return Ok(d);
        }
        if attempt == 0 {
            note("Plug your iPhone in with a cable and unlock it...");
        }
        tokio::time::sleep(std::time::Duration::from_secs(2)).await;
    }
    Err("No iPhone found over USB. Check the cable, unlock the phone and try again.".into())
}

async fn ensure_paired(addr: &UsbmuxdAddr, d: &UsbmuxdDevice) -> R<idevice::pairing_file::PairingFile> {
    let mut mux = addr.connect(1).await.map_err(|e| e.to_string())?;
    if let Ok(pf) = mux.get_pair_record(&d.udid).await {
        return Ok(pf);
    }
    note("On the iPhone, tap \"Trust\" and enter your passcode.");
    let buid = mux.get_buid().await.map_err(|e| e.to_string())?;
    let provider = d.to_provider(addr.clone(), LABEL);
    let host_id = uuid::Uuid::new_v4().to_string().to_uppercase();
    let mut last = String::new();
    for _ in 0..60 {
        let mut lc = LockdownClient::connect(&provider).await.map_err(|e| e.to_string())?;
        match lc.pair(host_id.clone(), buid.clone(), Some("Assign Installer")).await {
            Ok(mut pf) => {
                pf.udid = Some(d.udid.clone());
                let bytes = pf.clone().serialize().map_err(|e| e.to_string())?;
                let mut mux2 = addr.connect(2).await.map_err(|e| e.to_string())?;
                mux2.save_pair_record(&d.udid, bytes).await.map_err(|e| format!("Couldn't save pairing: {e}"))?;
                return Ok(pf);
            }
            Err(e) => {
                last = e.to_string();
                let l = last.to_lowercase();
                if l.contains("passwordprotected") || l.contains("password") {
                    note("Unlock the iPhone...");
                } else if l.contains("userdenied") {
                    return Err("You tapped \"Don't Trust\". Unplug, plug back in and tap Trust.".into());
                }
                tokio::time::sleep(std::time::Duration::from_secs(2)).await;
            }
        }
    }
    Err(format!("Pairing didn't finish ({last})."))
}

async fn enable_network_lockdown(
    provider: &idevice::provider::UsbmuxdProvider,
    pf: &idevice::pairing_file::PairingFile,
) -> R<()> {
    let mut lc = LockdownClient::connect(provider).await.map_err(|e| e.to_string())?;
    lc.start_session(pf).await.map_err(|e| e.to_string())?;
    lc.set_value("EnableWifiDebugging", plist::Value::Boolean(true), Some("com.apple.mobile.wireless_lockdown"))
        .await
        .map_err(|e| e.to_string())?;
    Ok(())
}

/// Creates a RemotePairing (RPPairing) record over USB. No prompt: the USB link is already trusted.
async fn make_remote_pairing(provider: &idevice::provider::UsbmuxdProvider) -> R<Vec<u8>> {
    use idevice::remote_pairing::{RemotePairingLockdownService, RpPairingFile};
    let service = RemotePairingLockdownService::connect(provider).await.map_err(|e| e.to_string())?;
    let mut client = service.into_client(RP_HOSTNAME).map_err(|e| e.to_string())?;
    let mut rp = RpPairingFile::generate(RP_HOSTNAME);
    client
        .connect(&mut rp, async || "000000".to_string())
        .await
        .map_err(|e| e.to_string())?;
    Ok(rp.to_bytes())
}

/// Details about the connected iPhone for Documents/device.json. Name, model and iOS version are
/// best-effort; the UDID always comes from usbmux.
async fn device_info(
    provider: &idevice::provider::UsbmuxdProvider,
    pf: &idevice::pairing_file::PairingFile,
    udid: &str,
) -> Vec<(&'static str, String)> {
    let mut out = vec![("udid", udid.to_string())];
    if let Ok(mut lc) = LockdownClient::connect(provider).await {
        if lc.start_session(pf).await.is_ok() {
            for (key, field) in [("DeviceName", "name"), ("ProductType", "productType"), ("ProductVersion", "iosVersion")] {
                if let Ok(plist::Value::String(v)) = lc.get_value(Some(key), None).await {
                    out.push((field, v));
                }
            }
        }
    }
    out
}

fn json_string(s: &str) -> String {
    let mut o = String::from("\"");
    for c in s.chars() {
        match c {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            c if (c as u32) < 0x20 => o.push_str(&format!("\\u{:04x}", c as u32)),
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

async fn write_afc_file(afc: &mut idevice::afc::AfcClient, path: &str, bytes: &[u8]) -> R<()> {
    let mut f = afc
        .open(path, idevice::afc::opcode::AfcFopenMode::WrOnly)
        .await
        .map_err(|e| e.to_string())?;
    f.write_entire(bytes).await.map_err(|e| e.to_string())?;
    f.close().await.map_err(|e| e.to_string())?;
    Ok(())
}

async fn place_pairing_file(
    provider: &idevice::provider::UsbmuxdProvider,
    bundle_id: &str,
    mut pf: idevice::pairing_file::PairingFile,
    rp: Option<&[u8]>,
    udid: &str,
    info: &[(&str, String)],
) -> R<()> {
    // Always stamp the UDID usbmux reported, so the pairing record in the app carries it.
    pf.udid = Some(udid.to_string());
    let bytes = pf.serialize().map_err(|e| e.to_string())?;
    let ha = HouseArrestClient::connect(provider).await.map_err(|e| e.to_string())?;
    let mut afc = ha.vend_container(bundle_id).await.map_err(|e| e.to_string())?;
    let _ = afc.mk_dir("/Documents").await;
    write_afc_file(&mut afc, PAIRING_FILE_IN_APP, &bytes).await?;
    match rp {
        Some(rp) => write_afc_file(&mut afc, RP_PAIRING_FILE_IN_APP, rp).await?,
        // Don't leave a stale RemotePairing record from an earlier run (Assign prefers it).
        None => {
            let _ = afc.remove(RP_PAIRING_FILE_IN_APP).await;
        }
    }
    let json = format!(
        "{{{}}}",
        info.iter().map(|(k, v)| format!("{}:{}", json_string(k), json_string(v))).collect::<Vec<_>>().join(",")
    );
    write_afc_file(&mut afc, DEVICE_INFO_IN_APP, json.as_bytes()).await?;
    Ok(())
}

async fn fetch_ipa(src: Option<&str>) -> R<PathBuf> {
    let src = src.unwrap_or(DEFAULT_IPA_URL);
    if !src.starts_with("http://") && !src.starts_with("https://") {
        let p = PathBuf::from(src);
        if !p.exists() {
            return Err(format!("IPA not found: {}", p.display()));
        }
        return Ok(p);
    }
    note("Downloading the latest Assign...");
    let resp = reqwest::get(src).await.map_err(|e| format!("Download failed: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("Download failed: HTTP {}", resp.status()));
    }
    let bytes = resp.bytes().await.map_err(|e| format!("Download failed: {e}"))?;
    let path = std::env::temp_dir().join("AssignInstaller-Assign.ipa");
    tokio::fs::write(&path, &bytes).await.map_err(|e| e.to_string())?;
    note(&format!("Downloaded {:.1} MB", bytes.len() as f64 / 1_048_576.0));
    Ok(path)
}

async fn two_factor(params: TwoFactorCallbackParams) -> Result<TwoFactorCallbackResponse, rootcause::Report> {
    if params.unknown {
        note("That code method didn't work. Type d to send a code to your Apple devices.");
    } else if params.sms {
        let n = params
            .numbers
            .iter()
            .find(|n| Some(n.id) == params.selected_number_id)
            .map(|n| n.number_with_dial_code.clone())
            .unwrap_or_default();
        note(&format!("Apple texted a code to {n}."));
    } else {
        note("Apple sent a code to your other Apple devices.");
    }
    for n in params.numbers.iter().filter(|n| Some(n.id) != params.selected_number_id) {
        note(&format!("Type p{} to get a text at {}", n.id, n.number_with_dial_code));
    }
    let code = ask("6-digit code (r = resend, d = devices): ");
    if let Some(id) = code.strip_prefix('p').and_then(|s| s.parse::<u32>().ok()) {
        return Ok(TwoFactorCallbackResponse::SendSms(id));
    }
    Ok(match code.as_str() {
        "d" => TwoFactorCallbackResponse::SendToDevices,
        "r" => TwoFactorCallbackResponse::ResendCode,
        c => TwoFactorCallbackResponse::SubmitCode(c.to_string()),
    })
}

fn pick_team(teams: &Vec<DeveloperTeam>) -> Option<String> {
    if teams.len() == 1 {
        return Some(teams[0].team_id.clone());
    }
    note("Choose a team:");
    for (i, t) in teams.iter().enumerate() {
        note(&format!("{}: {} ({})", i + 1, t.name.as_deref().unwrap_or("Unnamed"), t.team_id));
    }
    let n: usize = ask("Number: ").parse().ok()?;
    teams.get(n.checked_sub(1)?).map(|t| t.team_id.clone())
}

async fn pick_certs_to_revoke(certs: Vec<DevelopmentCertificate>) -> Result<Option<Vec<String>>, rootcause::Report> {
    note("Your Apple ID already has the most signing certificates allowed.");
    note("Pick ones to revoke (apps signed with them stop opening until re-signed):");
    for (i, c) in certs.iter().enumerate() {
        note(&format!("{}: {} on {}", i + 1, c.name.as_deref().unwrap_or("Unnamed"), c.machine_name.as_deref().unwrap_or("unknown")));
    }
    let sel: Vec<String> = ask("Numbers, comma-separated (blank = cancel): ")
        .split(',')
        .filter_map(|s| s.trim().parse::<usize>().ok())
        .filter_map(|n| certs.get(n.checked_sub(1)?))
        .map(|c| c.serial_number.clone().unwrap_or_default())
        .collect();
    Ok(if sel.is_empty() { None } else { Some(sel) })
}
