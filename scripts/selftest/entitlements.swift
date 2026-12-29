// CI self-test for bundle-ID suffix rules and entitlement rewriting.
import Foundation

func check(_ name: String, _ ok: Bool) {
	print((ok ? "PASS " : "FAIL ") + name)
	if !ok { exit(1) }
}

@main
enum EntitlementSelfTest {
static func main() {

let team = "8NV9D4GF7J"
let originalID = "com.automattic.beeper"
let signedID = originalID + "." + team

check("free team suffixes", ResignEntitlements.signedBundleIdentifier(original: originalID, teamID: team, freeTeam: true) == signedID)
check("free team does not double suffix", ResignEntitlements.signedBundleIdentifier(original: signedID, teamID: team, freeTeam: true) == signedID)
check("paid team keeps the bundle id", ResignEntitlements.signedBundleIdentifier(original: originalID, teamID: team, freeTeam: false) == originalID)
check("ppq string is not a team suffix", ResignEntitlements.signedBundleIdentifier(original: originalID, teamID: team, freeTeam: false) != originalID + ".abc123")

// The shape of a free-team profile from downloadTeamProvisioningProfile: wildcard keychain, no app groups, no iCloud, no push.
let freeProfile: [String: Any] = [
	"application-identifier": "\(team).\(signedID)",
	"com.apple.developer.team-identifier": team,
	"get-task-allow": true,
	"keychain-access-groups": ["\(team).*"]
]
let originalEntitlements: [String: Any] = [
	"application-identifier": "ABCD123456.\(originalID)",
	"keychain-access-groups": ["ABCD123456.\(originalID)", "ABCD123456.\(originalID).shared", "com.apple.token"],
	"com.apple.security.application-groups": ["group.\(originalID)", "group.shared"],
	"com.apple.developer.icloud-container-identifiers": ["iCloud.\(originalID)"],
	"com.apple.developer.ubiquity-kvstore-identifier": "ABCD123456.\(originalID)",
	"aps-environment": "production"
]
let resigned = ResignEntitlements.resign(
	originalBundleID: originalID,
	signedBundleID: signedID,
	originalEntitlements: originalEntitlements,
	profileEntitlements: freeProfile,
	teamID: team
)
check("application identifier matches the profile", resigned["application-identifier"] as? String == "\(team).\(signedID)")
check("get-task-allow stays", resigned["get-task-allow"] as? Bool == true)
check("team id stays", resigned["com.apple.developer.team-identifier"] as? String == team)
let groups = resigned["keychain-access-groups"] as? [String] ?? []
check("own keychain group is first", groups.first == "\(team).\(signedID)")
check("patched keychain group is allowed", groups.contains("\(team).\(originalID)"))
check("shared keychain group keeps the suffix the binary will request", groups.contains("\(team).\(originalID).shared"))
check("bundle id inside a keychain group is rewritten", groups.contains("\(team).\(signedID).shared"))
check("wildcard keychain group is kept", groups.contains("\(team).*"))
check("apple token group is dropped", !groups.contains("com.apple.token"))
check("every keychain group matches the profile wildcard", groups.allSatisfy { ResignEntitlements.value($0, matches: "\(team).*") || $0 == "\(team).*" })
check("free profile drops app groups", resigned["com.apple.security.application-groups"] == nil)
check("free profile drops icloud containers", resigned["com.apple.developer.icloud-container-identifiers"] == nil)
check("free profile drops kvstore", resigned["com.apple.developer.ubiquity-kvstore-identifier"] == nil)
check("free profile drops push", resigned["aps-environment"] == nil)

let paidProfile: [String: Any] = [
	"application-identifier": "\(team).\(originalID)",
	"com.apple.developer.team-identifier": team,
	"get-task-allow": true,
	"keychain-access-groups": ["\(team).*"],
	"com.apple.security.application-groups": ["group.\(originalID).\(team)"],
	"com.apple.developer.icloud-container-identifiers": ["iCloud.\(originalID).\(team)"],
	"com.apple.developer.ubiquity-kvstore-identifier": "\(team).\(originalID)"
]
// Paid account, bundle ID unchanged, but the binary still names the original team.
let paid = ResignEntitlements.resign(
	originalBundleID: originalID,
	signedBundleID: originalID,
	originalEntitlements: originalEntitlements,
	profileEntitlements: paidProfile,
	teamID: team
)
let paidGroups = paid["com.apple.security.application-groups"] as? [String] ?? []
check("registered app group is kept", paidGroups == ["group.\(originalID).\(team)"])
let paidCloud = paid["com.apple.developer.icloud-container-identifiers"] as? [String] ?? []
check("registered icloud container is kept", paidCloud == ["iCloud.\(originalID).\(team)"])
check("kvstore uses the new team", paid["com.apple.developer.ubiquity-kvstore-identifier"] as? String == "\(team).\(originalID)")
check("paid application identifier is the original bundle", paid["application-identifier"] as? String == "\(team).\(originalID)")

check("same identity does not resign", !ResignEntitlements.needsResign(originalBundleID: originalID, signedBundleID: originalID, originalEntitlements: ["application-identifier": "\(team).\(originalID)"], teamID: team))
check("changed bundle id resigns", ResignEntitlements.needsResign(originalBundleID: originalID, signedBundleID: signedID, originalEntitlements: [:], teamID: team))
check("foreign team resigns", ResignEntitlements.needsResign(originalBundleID: originalID, signedBundleID: originalID, originalEntitlements: originalEntitlements, teamID: team))

let mappedGroup = ResignEntitlements.mapSharedIdentifier("group.\(originalID)", originalBundleID: originalID, signedBundleID: signedID, teamID: team, forceUnique: true)
check("app group follows the new bundle id", mappedGroup == "group.\(signedID)")
let twice = ResignEntitlements.mapSharedIdentifier(mappedGroup, originalBundleID: originalID, signedBundleID: signedID, teamID: team, forceUnique: true)
check("app group mapping is stable", twice == mappedGroup)
let unrelated = ResignEntitlements.mapSharedIdentifier("group.shared", originalBundleID: originalID, signedBundleID: signedID, teamID: team, forceUnique: true)
check("unrelated app group gets the team id", unrelated == "group.shared.\(team)")

let plist: [String: Any] = [
	"CFBundleIdentifier": signedID,
	"NSExtension": ["NSExtensionFileProviderDocumentGroup": "group.\(originalID)"],
	"NSUbiquitousContainers": ["iCloud.\(originalID)": ["NSUbiquitousContainerIsDocumentScopePublic": true]]
]
let rewrittenPlist = ResignEntitlements.rewritingInfoPlist(plist, originalBundleID: originalID, signedBundleID: signedID, teamID: team)
let ext = rewrittenPlist?["NSExtension"] as? [String: Any]
check("file provider group is rewritten", ext?["NSExtensionFileProviderDocumentGroup"] as? String == "group.\(signedID)")
let clouds = rewrittenPlist?["NSUbiquitousContainers"] as? [String: Any]
check("icloud container key is rewritten", clouds?["iCloud.\(signedID)"] != nil)
check("unchanged plist is left alone", ResignEntitlements.rewritingInfoPlist(["CFBundleIdentifier": originalID], originalBundleID: originalID, signedBundleID: originalID, teamID: team) == nil)
check("already substituted file-provider group is left alone", ResignEntitlements.rewritingInfoPlist(["NSExtension": ["NSExtensionFileProviderDocumentGroup": "group.\(signedID).share"]], originalBundleID: originalID, signedBundleID: signedID, teamID: team) == nil)

// Developer-services responses, nested and flat.
let nested: [String: Any] = [
	"applicationGroupList": [[
		"applicationGroup": [
			"applicationGroupIdentifier": "group.\(signedID)",
			"applicationGroupId": "PORTAL1",
			"name": "Beeper"
		]
	]],
	"resultCode": 0
]
let flat: [String: Any] = ["identifier": "group.\(signedID)", "applicationGroup": "PORTAL1", "name": "Beeper"]
check("nested app group record", ResignEntitlements.applicationGroupRecords(nested).first?.portalID == "PORTAL1" && ResignEntitlements.applicationGroupRecords(nested).first?.identifier == "group.\(signedID)")
check("flat app group record", ResignEntitlements.applicationGroupRecords(flat).first?.portalID == "PORTAL1")
let cloud: [String: Any] = ["cloudContainer": ["identifier": "iCloud.\(signedID)", "cloudContainerId": "CLOUD1"]]
check("cloud container record", ResignEntitlements.cloudContainerRecords(cloud).first?.portalID == "CLOUD1")

let prefix = Data("junk".utf8)
let xml = prefix + Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>TeamIdentifier</key><array><string>\(team)</string></array><key>Entitlements</key><dict><key>application-identifier</key><string>\(team).\(signedID)</string><key>keychain-access-groups</key><array><string>\(team).*</string></array></dict></dict></plist>".utf8) + Data("trailing".utf8)
if let parsed = ResignEntitlements.readProvision(xml) {
	check("provision team", parsed.teamID == team)
	check("provision keychain", (parsed.entitlements["keychain-access-groups"] as? [String]) == ["\(team).*"])
} else {
	check("provision parses", false)
}

let dir = FileManager.default.temporaryDirectory.appendingPathComponent("assign-entitlements-\(UUID().uuidString)", isDirectory: true)
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let file = dir.appendingPathComponent("bin")
let oldGroup = "ABCD123456.\(originalID)"
let utf8 = Data("before \(oldGroup) after".utf8)
var utf16 = Data()
for byte in "before \(oldGroup) after".utf8 { utf16.append(byte); utf16.append(0) }
try! (utf8 + utf16).write(to: file)
ResignEntitlements.patchKeychainGroups(in: dir, groups: [oldGroup, "com.apple.token"], teamID: team)
let patched = try! Data(contentsOf: file)
let expect8 = Data("before \(team).\(originalID) after".utf8)
check("utf8 team prefix patched", patched.prefix(expect8.count) == expect8)
var expect16 = Data()
for byte in "before \(team).\(originalID) after".utf8 { expect16.append(byte); expect16.append(0) }
check("utf16 team prefix patched", patched.dropFirst(expect8.count) == expect16)
check("patch keeps the file length", patched.count == utf8.count + utf16.count)
try? FileManager.default.removeItem(at: dir)

check("wildcard match", ResignEntitlements.value("\(team).\(signedID)", matches: "\(team).*"))
check("wildcard rejects another team", !ResignEntitlements.value("ABCD123456.\(originalID)", matches: "\(team).*"))
check("exact match", ResignEntitlements.value("group.\(signedID)", matches: "group.\(signedID)"))

let stripped = ResignEntitlements.strippedEntitlements(original: originalEntitlements, signed: resigned)
check("stripped includes app groups", stripped.contains("com.apple.security.application-groups"))
check("stripped includes icloud containers", stripped.contains("com.apple.developer.icloud-container-identifiers"))
check("stripped includes kvstore", stripped.contains("com.apple.developer.ubiquity-kvstore-identifier"))
check("stripped includes push", stripped.contains("aps-environment"))
check("stripped omits keychain groups", !stripped.contains("keychain-access-groups"))
check("stripped omits the application identifier", !stripped.contains("application-identifier"))
check("stripped omits get-task-allow", !stripped.contains("get-task-allow"))

var withSiri = originalEntitlements
withSiri["com.apple.developer.siri"] = true
let resignedSiri = ResignEntitlements.resign(
	originalBundleID: originalID,
	signedBundleID: signedID,
	originalEntitlements: withSiri,
	profileEntitlements: freeProfile,
	teamID: team
)
let siriStripped = ResignEntitlements.strippedEntitlements(original: withSiri, signed: resignedSiri)
check("stripped includes siri", siriStripped.contains("com.apple.developer.siri"))
check("shim covers the free-account set", ResignEntitlements.compatibilityShims(for: siriStripped) == ["siri", "app-groups", "push", "icloud"])
check("siri display name", ResignEntitlements.displayName(forEntitlement: "com.apple.developer.siri") == "Siri")
check("push display name", ResignEntitlements.displayName(forEntitlement: "aps-environment") == "Push Notifications")
check("unknown entitlement shortens", ResignEntitlements.displayName(forEntitlement: "com.apple.developer.example-feature") == "example-feature")
check("false is not granted", !ResignEntitlements.isGranted(false))
check("true is granted", ResignEntitlements.isGranted(true))
check("empty array is not granted", !ResignEntitlements.isGranted([String]()))
check("group list is granted", ResignEntitlements.isGranted(["group.\(originalID)"]))
check("empty string is not granted", !ResignEntitlements.isGranted(""))

let paidStripped = ResignEntitlements.strippedEntitlements(original: withSiri, signed: paid)
check("paid keeps app groups", !paidStripped.contains("com.apple.security.application-groups"))
check("paid keeps icloud containers", !paidStripped.contains("com.apple.developer.icloud-container-identifiers"))
check("paid still drops push", paidStripped.contains("aps-environment"))
check("paid still drops siri", paidStripped.contains("com.apple.developer.siri"))
check("paid shims skip app groups", !ResignEntitlements.compatibilityShims(for: paidStripped).contains("app-groups"))
check("paid shims keep siri and push", ResignEntitlements.compatibilityShims(for: paidStripped).contains("siri") && ResignEntitlements.compatibilityShims(for: paidStripped).contains("push"))

let deniedSigned = resignedSiri.merging(["com.apple.developer.siri": false]) { $1 }
check("explicit false counts as removed", ResignEntitlements.strippedEntitlements(original: withSiri, signed: deniedSigned).contains("com.apple.developer.siri"))

// 2.13.31: old Beeper 2.4.2 (App Store team 5RAVPFYA2Q) signed with a developer certificate, bundle ID kept.
let beeperTeam = "DEVTEAM001"
let beeperID = "com.beeper.chat.ios"
let beeperEntitlements: [String: Any] = [
	"application-identifier": "5RAVPFYA2Q.\(beeperID)",
	"com.apple.developer.team-identifier": "5RAVPFYA2Q",
	"keychain-access-groups": ["5RAVPFYA2Q.\(beeperID).keychain.shared"],
	"com.apple.security.application-groups": ["group.beeper.chat.ios"],
	"aps-environment": "production"
]
let wildcardDevProfile: [String: Any] = [
	"application-identifier": "\(beeperTeam).*",
	"com.apple.developer.team-identifier": beeperTeam,
	"get-task-allow": true,
	"keychain-access-groups": ["\(beeperTeam).*"]
]
check("kept bundle id with foreign team still resigns", ResignEntitlements.needsResign(originalBundleID: beeperID, signedBundleID: beeperID, originalEntitlements: beeperEntitlements, teamID: beeperTeam))
let beeper = ResignEntitlements.resign(originalBundleID: beeperID, signedBundleID: beeperID, originalEntitlements: beeperEntitlements, profileEntitlements: wildcardDevProfile, teamID: beeperTeam)
check("wildcard application identifier becomes the concrete app id", beeper["application-identifier"] as? String == "\(beeperTeam).\(beeperID)")
let beeperKeychain = beeper["keychain-access-groups"] as? [String] ?? []
check("beeper shared keychain group moves to the signing team", beeperKeychain.contains("\(beeperTeam).\(beeperID).keychain.shared"))
check("no beeper keychain group keeps the old team", !beeperKeychain.contains { $0.hasPrefix("5RAVPFYA2Q.") })
check("developer profile without app groups drops them", beeper["com.apple.security.application-groups"] == nil)
check("dropped beeper app groups get the helper", ResignEntitlements.compatibilityShims(for: ResignEntitlements.strippedEntitlements(original: beeperEntitlements, signed: beeper)).contains("app-groups"))

var groupDevProfile = wildcardDevProfile
groupDevProfile["com.apple.security.application-groups"] = ["group.beeper.chat.ios"]
let beeperKeptGroup = ResignEntitlements.resign(originalBundleID: beeperID, signedBundleID: beeperID, originalEntitlements: beeperEntitlements, profileEntitlements: groupDevProfile, teamID: beeperTeam)
check("app group the profile grants by its own name is kept", (beeperKeptGroup["com.apple.security.application-groups"] as? [String]) == ["group.beeper.chat.ios"])
check("kept app group leaves Info.plist group alone", ResignEntitlements.aligningInfoPlistGroups(["applicationGroupIdentifier": "group.beeper.chat.ios"], signedEntitlements: beeperKeptGroup) == nil)

var renamedDevProfile = wildcardDevProfile
renamedDevProfile["com.apple.security.application-groups"] = ["group.beeper.chat.ios.\(beeperTeam)"]
let beeperRenamed = ResignEntitlements.resign(originalBundleID: beeperID, signedBundleID: beeperID, originalEntitlements: beeperEntitlements, profileEntitlements: renamedDevProfile, teamID: beeperTeam)
check("team-suffixed app group is used when the profile grants it", (beeperRenamed["com.apple.security.application-groups"] as? [String]) == ["group.beeper.chat.ios.\(beeperTeam)"])
let aligned = ResignEntitlements.aligningInfoPlistGroups(["applicationGroupIdentifier": "group.beeper.chat.ios"], signedEntitlements: beeperRenamed)
check("Info.plist app group follows the renamed group", aligned?["applicationGroupIdentifier"] as? String == "group.beeper.chat.ios.\(beeperTeam)")
check("dropped app group leaves Info.plist group alone", ResignEntitlements.aligningInfoPlistGroups(["applicationGroupIdentifier": "group.beeper.chat.ios"], signedEntitlements: beeper) == nil)

let kcDir = FileManager.default.temporaryDirectory.appendingPathComponent("assign-beeper-\(UUID().uuidString)", isDirectory: true)
try! FileManager.default.createDirectory(at: kcDir, withIntermediateDirectories: true)
let kcInfo: [String: Any] = ["keychainAccessGroup": "5RAVPFYA2Q.\(beeperID).keychain.shared", "applicationGroupIdentifier": "group.beeper.chat.ios"]
try! PropertyListSerialization.data(fromPropertyList: kcInfo, format: .binary, options: 0).write(to: kcDir.appendingPathComponent("Info.plist"))
ResignEntitlements.patchKeychainGroups(in: kcDir, groups: ["5RAVPFYA2Q.\(beeperID).keychain.shared"], teamID: beeperTeam)
let kcPatched = (try! PropertyListSerialization.propertyList(from: Data(contentsOf: kcDir.appendingPathComponent("Info.plist")), options: [], format: nil)) as! [String: Any]
check("binary Info.plist keychainAccessGroup moves to the signing team", kcPatched["keychainAccessGroup"] as? String == "\(beeperTeam).\(beeperID).keychain.shared")

print("entitlement self-test ok")
check("automatic keychain shim for Messenger", ResignEntitlements.needsAutomaticKeychainShim(bundleID: "com.facebook.Messenger"))
check("automatic keychain shim for Messenger extension", ResignEntitlements.needsAutomaticKeychainShim(bundleID: "com.facebook.Messenger.NotificationServiceExtension"))
check("automatic keychain shim for Instagram", ResignEntitlements.needsAutomaticKeychainShim(bundleID: "com.burbn.instagram"))
check("automatic keychain shim for Facebook", ResignEntitlements.needsAutomaticKeychainShim(bundleID: "com.facebook.Facebook"))
check("automatic keychain shim for Beeper", ResignEntitlements.needsAutomaticKeychainShim(bundleID: "com.automattic.beeper"))
check("unrelated bundle id not hardcoded", !ResignEntitlements.needsAutomaticKeychainShim(bundleID: "com.example.demo"))

let msgMainSigned: [String: Any] = [
	"application-identifier": "\(team).com.facebook.Messenger",
	"keychain-access-groups": ["\(team).com.facebook.Messenger", "\(team).platformFamily", "\(team).*"]
]
let msgExtSigned: [String: Any] = [
	"application-identifier": "\(team).com.facebook.Messenger.NotificationServiceExtension",
	"keychain-access-groups": ["\(team).com.facebook.Messenger.NotificationServiceExtension", "\(team).platformFamily", "\(team).*"]
]
check("shared keychain group picks common non-wildcard group", ResignEntitlements.preferredSharedKeychainGroup(mainSigned: msgMainSigned, extensionSigned: [msgExtSigned]) == "\(team).platformFamily")

}
}
