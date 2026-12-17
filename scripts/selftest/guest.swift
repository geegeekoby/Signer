// Self-test for guest signing decisions, Mach-O encryption/team checks, and the reinstall gate.
import Foundation

func check(_ name: String, _ ok: Bool) {
	print((ok ? "PASS " : "FAIL ") + name)
	if !ok { exit(1) }
}

@main
struct GuestSelfTest {
	static func main() throws {
		try run()
	}
}

func run() throws {
check("serial strips leading zeros", SerialHex.normalize("00ab") == "AB")
check("serial keeps a single zero", SerialHex.normalize("000") == "0")
check("serial ignores non-hex", SerialHex.normalize("0x0A-B") == "AB")

let host = ["00AA"]
check("matching key signs with the host", GuestSignPlan.decide(encrypted: false, signedIn: true, keySerial: "aa", hostSerials: host) == .signWithHost)
check("other key does not sign the guest", GuestSignPlan.decide(encrypted: false, signedIn: true, keySerial: "BB", hostSerials: host) == .needsHostResign)
check("profile without a key asks for the Apple ID", GuestSignPlan.decide(encrypted: false, signedIn: false, keySerial: nil, hostSerials: host) == .needsAppleID)
check("signed in without a saved key asks for the Apple ID", GuestSignPlan.decide(encrypted: false, signedIn: true, keySerial: nil, hostSerials: host) == .needsAppleID)
check("encrypted wins over a matching key", GuestSignPlan.decide(encrypted: true, signedIn: true, keySerial: "AA", hostSerials: host) == .encrypted)
check("no profile and no key is ad-hoc", GuestSignPlan.decide(encrypted: false, signedIn: false, keySerial: nil, hostSerials: []) == .adhoc)
check("no profile but a phone key still needs a re-sign", GuestSignPlan.decide(encrypted: false, signedIn: true, keySerial: "AA", hostSerials: []) == .needsHostResign)

let certs: [(serial: String, machineName: String?)] = [
	("00AA", "AssignInstaller"),
	("BB", "Assign - iPhone"),
	("CC", "WindowsBox")
]
let kept = HostCertPolicy.revocableSerials(certs: certs, hostSerials: ["AA"], replacingHost: false)
check("running certificate is not revoked", kept == ["BB"])
let replacing = HostCertPolicy.revocableSerials(certs: certs, hostSerials: ["AA"], replacingHost: true)
check("re-sign may replace the running certificate", replacing == ["AA", "BB"])
check("a foreign machine is never revoked", !replacing.contains("CC"))

check("unpaired blocks reinstall", ReinstallGate.blocker(paired: false, vpnReady: true) == .notPaired)
check("vpn off blocks reinstall", ReinstallGate.blocker(paired: true, vpnReady: false) == .vpnOff)
check("paired and vpn is ready", ReinstallGate.blocker(paired: true, vpnReady: true) == nil)
check("pairing message names pairing", ReinstallGate.message(.notPaired).lowercased().contains("pairing"))
check("vpn message names the loopback vpn", ReinstallGate.message(.vpnOff).lowercased().contains("loopback vpn"))
check("vpn message does not look like a pairing failure", !ReinstallGate.message(.vpnOff).lowercased().contains("pairing"))

check("never suspend before installd accepts the package", !SelfInstallExit.suspendBeforeInstall(replacingSelf: true))
check("quit after a successful self-install", SelfInstallExit.exitAfterSuccess(replacingSelf: true))
check("other apps stay open", !SelfInstallExit.exitAfterSuccess(replacingSelf: false))
check("quit once installd is underway", SelfInstallExit.exitWhenProgress(replacingSelf: true, percent: 90))
check("do not quit at the start of the install", !SelfInstallExit.exitWhenProgress(replacingSelf: true, percent: 10))
check("a blank install error is still shown", InstallFailureText.display(localized: "  ", fallback: "") == "The install failed, and Assign didn't receive an error from iOS.")
check("localized install error is kept", InstallFailureText.display(localized: "installd refused the app", fallback: "other") == "installd refused the app")

func le(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)] }
func be(_ v: UInt32) -> [UInt8] { [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)] }

func encryptedSlice(cryptid: UInt32) -> [UInt8] {
	var b: [UInt8] = []
	b += [0xCF, 0xFA, 0xED, 0xFE]
	b += le(0x0100000C) // CPU_TYPE_ARM64
	b += le(0) // subtype
	b += le(2) // MH_EXECUTE
	b += le(1) // ncmds
	b += le(24) // sizeofcmds
	b += le(0) // flags
	b += le(0) // reserved
	b += le(0x2C) // LC_ENCRYPTION_INFO_64
	b += le(24)
	b += le(0) // cryptoff
	b += le(0) // cryptsize
	b += le(cryptid)
	b += le(0) // pad
	return b
}

let encrypted = Data(encryptedSlice(cryptid: 1))
check("fairplay cryptid is encrypted", MachOGuestInspect.isEncrypted(encrypted))
check("cryptid zero is not encrypted", !MachOGuestInspect.isEncrypted(Data(encryptedSlice(cryptid: 0))))

// Thin arm64 with a code directory whose team id is 8NV9D4GF7J.
let team = Array("8NV9D4GF7J".utf8) + [0]
var cd = [UInt8](repeating: 0, count: 64)
cd.replaceSubrange(0..<4, with: be(0xFADE0C02))
cd.replaceSubrange(8..<12, with: be(0x20400))
cd.replaceSubrange(48..<52, with: be(64)) // teamOffset
cd += team
let cdStart = 20 // superblob header 12 + one index 8
var blob = [UInt8]()
blob += be(0xFADE0CC0)
blob += be(UInt32(12 + 8 + cd.count))
blob += be(1)
blob += be(0) // CSSLOT_CODEDIRECTORY
blob += be(UInt32(cdStart))
blob += cd

let sigAt = 64
var macho = [UInt8](repeating: 0, count: sigAt)
macho.replaceSubrange(0..<4, with: [0xCF, 0xFA, 0xED, 0xFE])
macho.replaceSubrange(4..<8, with: le(0x0100000C))
macho.replaceSubrange(16..<20, with: le(1)) // ncmds
macho.replaceSubrange(20..<24, with: le(16)) // sizeofcmds
macho.replaceSubrange(32..<36, with: le(0x1D)) // LC_CODE_SIGNATURE
macho.replaceSubrange(36..<40, with: le(16))
macho.replaceSubrange(40..<44, with: le(UInt32(sigAt)))
macho.replaceSubrange(44..<48, with: le(UInt32(blob.count)))
macho += blob
let signed = Data(macho)
check("team id comes from the code directory", MachOGuestInspect.teamID(signed) == "8NV9D4GF7J")
check("signed unencrypted binary is not fairplay", !MachOGuestInspect.isEncrypted(signed))

// Same encrypted slice inside a fat header, past the first page, so the reader has to seek.
var fat = [UInt8]()
fat += [0xCA, 0xFE, 0xBA, 0xBE]
fat += be(1)
fat += be(0x0100000C)
fat += be(0)
let slice = encryptedSlice(cryptid: 1)
fat += be(4096) // offset
fat += be(UInt32(slice.count))
fat += be(14) // align
fat += [UInt8](repeating: 0, count: 4096 - fat.count)
fat += slice
let fatURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("assign-guest-\(UUID().uuidString).macho")
try Data(fat).write(to: fatURL)
check("fat slice cryptid is seen from the file", MachOGuestInspect.isEncrypted(at: fatURL))
try? FileManager.default.removeItem(at: fatURL)

let signedURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("assign-guest-\(UUID().uuidString).macho")
try signed.write(to: signedURL)
check("team id is read back from the file", MachOGuestInspect.teamID(at: signedURL) == "8NV9D4GF7J")
try? FileManager.default.removeItem(at: signedURL)

let plist = "junk<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>TeamIdentifier</key><array><string>8NV9D4GF7J</string></array><key>Entitlements</key><dict><key>application-identifier</key><string>8NV9D4GF7J.com.geegeekoby.assign.8NV9D4GF7J</string><key>get-task-allow</key><true/><key>com.apple.developer.team-identifier</key><string>8NV9D4GF7J</string></dict></dict></plist>".data(using: .utf8)!
let parsed = ProvisionPlist.dictionary(from: plist)
check("profile plist is found inside the cms wrapper", parsed != nil)
check("profile team id", ProvisionPlist.teamID(parsed ?? [:]) == "8NV9D4GF7J")
let ents = ProvisionPlist.entitlements(parsed ?? [:])
check("profile keeps get-task-allow", (ents?["get-task-allow"] as? Bool) == true)
check("profile application identifier is Assign's", (ents?["application-identifier"] as? String) == "8NV9D4GF7J.com.geegeekoby.assign.8NV9D4GF7J")

print("all guest self-tests passed")
}
