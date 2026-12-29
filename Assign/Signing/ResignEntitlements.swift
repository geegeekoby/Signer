//
//  ResignEntitlements.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  When a signed app's bundle ID or team changes, rewrite the entitlements zsign embeds
//  so they stay inside the provisioning profile Assign actually downloaded.
//

import Foundation

/// Pure bundle-ID and entitlement rules for resigning. No UIKit, so the self-test can compile it alone.
enum ResignEntitlements {
	/// Bundle ID to register. Free Apple ID teams cannot claim an ID another developer already
	/// registered, so the team ID is appended. Paid teams keep the original ID. Imported
	/// certificates never come through here; PPQ Protection appends its own random string.
	static func signedBundleIdentifier(original: String, teamID: String, freeTeam: Bool) -> String {
		guard freeTeam, !teamID.isEmpty else { return original }
		if original == teamID || original.hasSuffix("." + teamID) { return original }
		return original + "." + teamID
	}

	/// True when the embedded entitlements belong to a different team than the profile.
	static func foreignTeam(_ entitlements: [String: Any], teamID: String) -> Bool {
		if let id = entitlements["application-identifier"] as? String, let prefix = teamPrefix(of: id), prefix != teamID {
			return true
		}
		for group in strings(entitlements["keychain-access-groups"]) {
			if let prefix = teamPrefix(of: group), prefix != teamID { return true }
		}
		return false
	}

	/// The profile's entitlements are what iOS will allow. Rewrite only when the bundle ID
	/// changed or the binary still names another team's keychain, and keep the result inside the profile.
	static func needsResign(originalBundleID: String, signedBundleID: String, originalEntitlements: [String: Any], teamID: String) -> Bool {
		if originalBundleID != signedBundleID { return true }
		return foreignTeam(originalEntitlements, teamID: teamID)
	}

	/// Entitlements to pass to zsign. Starts from the profile (so nothing the profile does not
	/// grant can leak in) and rewrites keychain groups, app groups and iCloud containers.
	static func resign(
		originalBundleID: String,
		signedBundleID: String,
		originalEntitlements: [String: Any],
		profileEntitlements: [String: Any],
		teamID: String
	) -> [String: Any] {
		var result = profileEntitlements
		let forceUnique = originalBundleID != signedBundleID || foreignTeam(originalEntitlements, teamID: teamID)

		if let raw = result["application-identifier"] as? String {
			result["application-identifier"] = applicationIdentifier(teamID: teamID, signedBundleID: signedBundleID, profileValue: raw)
		}

		if let patterns = optionalStrings(profileEntitlements["keychain-access-groups"]) {
			let rewritten = keychainGroups(
				original: strings(originalEntitlements["keychain-access-groups"]),
				profile: patterns,
				originalBundleID: originalBundleID,
				signedBundleID: signedBundleID,
				teamID: teamID
			)
			if !rewritten.isEmpty { result["keychain-access-groups"] = rewritten }
		}

		rewriteList(
			"com.apple.security.application-groups",
			in: &result,
			profile: profileEntitlements,
			original: originalEntitlements,
			originalBundleID: originalBundleID,
			signedBundleID: signedBundleID,
			teamID: teamID,
			forceUnique: forceUnique
		)
		rewriteList(
			"com.apple.developer.icloud-container-identifiers",
			in: &result,
			profile: profileEntitlements,
			original: originalEntitlements,
			originalBundleID: originalBundleID,
			signedBundleID: signedBundleID,
			teamID: teamID,
			forceUnique: forceUnique
		)
		rewriteList(
			"com.apple.developer.ubiquity-container-identifiers",
			in: &result,
			profile: profileEntitlements,
			original: originalEntitlements,
			originalBundleID: originalBundleID,
			signedBundleID: signedBundleID,
			teamID: teamID,
			forceUnique: forceUnique
		)
		if let pattern = profileEntitlements["com.apple.developer.ubiquity-kvstore-identifier"] as? String,
		   let current = originalEntitlements["com.apple.developer.ubiquity-kvstore-identifier"] as? String {
			let mapped = mapSharedIdentifier(current, originalBundleID: originalBundleID, signedBundleID: signedBundleID, teamID: teamID, forceUnique: forceUnique)
			if value(mapped, matches: pattern) {
				result["com.apple.developer.ubiquity-kvstore-identifier"] = mapped
			}
		}
		return result
	}

	/// App group (or iCloud container) identifiers to register for this team.
	static func registerableIdentifiers(_ values: [String], originalBundleID: String, signedBundleID: String, teamID: String, forceUnique: Bool) -> [String] {
		var out: [String] = []
		for value in values {
			let mapped = mapSharedIdentifier(value, originalBundleID: originalBundleID, signedBundleID: signedBundleID, teamID: teamID, forceUnique: forceUnique)
			if !mapped.isEmpty && !out.contains(mapped) { out.append(mapped) }
		}
		return out
	}

	/// `XXXXXXXXXX.` team prefix, or nil when the string is not a team-scoped identifier.
	static func teamPrefix(of identifier: String) -> String? {
		guard identifier.count > 11 else { return nil }
		let dot = identifier.index(identifier.startIndex, offsetBy: 10)
		guard identifier[dot] == "." else { return nil }
		let prefix = identifier[..<dot]
		guard prefix.allSatisfy({ $0.isASCII && ($0.isNumber || ($0.isLetter && $0.isUppercase)) }) else { return nil }
		return String(prefix)
	}

	/// Length-preserving team-prefix swap, then bundle-ID substitution. Used for keychain groups
	/// the binary still names: the team ID is 10 characters either way, so the string can be patched in place.
	static func mapKeychainGroup(_ group: String, originalBundleID: String, signedBundleID: String, teamID: String) -> String {
		let swapped = swapTeam(group, to: teamID)
		return replacingBundle(swapped, original: originalBundleID, signed: signedBundleID)
	}

	/// App group / iCloud container under this team. When the original ID is already taken, the new
	/// bundle ID (or the team ID) is added so the team can register its own group.
	static func mapSharedIdentifier(_ value: String, originalBundleID: String, signedBundleID: String, teamID: String, forceUnique: Bool) -> String {
		let swapped = swapTeam(value, to: teamID)
		if originalBundleID != signedBundleID {
			let replaced = replacingBundle(swapped, original: originalBundleID, signed: signedBundleID)
			if replaced != swapped { return replaced }
		}
		// Already scoped to this team, or the new bundle ID is already in the string
		// (the plug-in pass substitutes it before this runs a second time).
		if forceUnique, !teamID.isEmpty, teamPrefix(of: swapped) != teamID, !swapped.hasSuffix("." + teamID) {
			if originalBundleID != signedBundleID, swapped.contains(signedBundleID) { return swapped }
			return swapped + "." + teamID
		}
		return swapped
	}

	/// File-provider and iCloud container ids inside Info.plist. Returns nil when nothing changed.
	static func rewritingInfoPlist(_ info: [String: Any], originalBundleID: String, signedBundleID: String, teamID: String) -> [String: Any]? {
		var info = info
		var changed = false
		let force = originalBundleID != signedBundleID
		if var ext = dictionary(info["NSExtension"]) {
			if let group = ext["NSExtensionFileProviderDocumentGroup"] as? String {
				let mapped = mapSharedIdentifier(group, originalBundleID: originalBundleID, signedBundleID: signedBundleID, teamID: teamID, forceUnique: force)
				if mapped != group {
					ext["NSExtensionFileProviderDocumentGroup"] = mapped
					info["NSExtension"] = ext
					changed = true
				}
			}
		}
		if let containers = dictionary(info["NSUbiquitousContainers"]) {
			var mapped: [String: Any] = [:]
			var containersChanged = false
			for (key, value) in containers {
				let newKey = mapSharedIdentifier(key, originalBundleID: originalBundleID, signedBundleID: signedBundleID, teamID: teamID, forceUnique: force)
				mapped[newKey] = value
				if newKey != key { containersChanged = true }
			}
			if containersChanged {
				info["NSUbiquitousContainers"] = mapped
				changed = true
			}
		}
		return changed ? info : nil
	}

	/// Info.plist keys that name an app group the app asks the system for.
	static let infoPlistGroupKeys = ["applicationGroupIdentifier", "AppGroupIdentifier", "RTCAppGroupIdentifier"]

	/// 2.13.31: when signing renamed an app group (for example group.x became group.x.TEAM), point the
	/// Info.plist group keys at the renamed group, but only when the signed entitlements grant the
	/// renamed one and not the original. Returns nil when nothing changed.
	static func aligningInfoPlistGroups(_ info: [String: Any], signedEntitlements: [String: Any]) -> [String: Any]? {
		let granted = strings(signedEntitlements["com.apple.security.application-groups"])
		guard !granted.isEmpty else { return nil }
		var info = info
		var changed = false
		for key in infoPlistGroupKeys {
			guard let group = info[key] as? String, !group.isEmpty, !granted.contains(group) else { continue }
			let renamed = granted.filter { $0.hasPrefix(group + ".") }
			if renamed.count == 1 {
				info[key] = renamed[0]
				changed = true
			}
		}
		return changed ? info : nil
	}

	/// Reads the plist embedded in a .mobileprovision (CMS wrapper around XML).
	static func readProvision(_ data: Data) -> (teamID: String, entitlements: [String: Any])? {
		guard var xml = slicePlist(data) else { return nil }
		if let plist = parsePlist(xml) { return provisionParts(plist) }
		// Trailing CMS bytes after the plist can make the first parse fail.
		guard let end = xml.range(of: Data("</plist>".utf8)) else { return nil }
		xml = Data(xml[xml.startIndex..<end.upperBound])
		guard let plist = parsePlist(xml) else { return nil }
		return provisionParts(plist)
	}

	/// Entitlement keys the original binary was granted that the signed plist no longer grants.
	/// Rewritten identities (bundle id, team, keychain groups) are not treated as removed.
	static func strippedEntitlements(original: [String: Any], signed: [String: Any]) -> [String] {
		let ignored: Set<String> = [
			"application-identifier",
			"com.apple.developer.team-identifier",
			"keychain-access-groups",
			"get-task-allow",
			"beta-reports-active",
			"com.apple.developer.default-data-protection"
		]
		var removed: [String] = []
		for key in original.keys.sorted() {
			if ignored.contains(key) { continue }
			if !isGranted(original[key]) { continue }
			if isGranted(signed[key]) { continue }
			removed.append(key)
		}
		return removed
	}

	/// True when a plist value actually enables the entitlement.
	static func isGranted(_ value: Any?) -> Bool {
		guard let value else { return false }
		if let flag = value as? Bool { return flag }
		if let text = value as? String { return !text.isEmpty }
		if let list = value as? NSArray { return list.count > 0 }
		if let number = value as? NSNumber {
			let type = String(cString: number.objCType)
			if type == "c" || type == "B" { return number.boolValue }
			return true
		}
		// A Swift array stored as Any does not cast to [Any]. Mirror still sees it as a collection.
		let mirror = Mirror(reflecting: value)
		if mirror.displayStyle == .collection || mirror.displayStyle == .set { return !mirror.children.isEmpty }
		return true
	}

	/// Apps that assemble keychain access groups at runtime (such as Meta apps formatting
	/// `T84QZS65DQ.%@`) or are known to lose sessions when resigned under another team.
	static func needsAutomaticKeychainShim(bundleID: String) -> Bool {
		let lower = bundleID.lowercased()
		return lower.hasPrefix("com.facebook.")
			|| lower == "com.burbn.instagram"
			|| lower.hasPrefix("com.burbn.instagram.")
			|| lower.hasPrefix("com.beeper.")
			|| lower.hasPrefix("im.beeper.")
			|| lower.hasPrefix("com.automattic.beeper")
	}

	/// Picks a single non-wildcard keychain access group granted to the main app (and shared with
	/// extensions when present) so the runtime keychain shim maps unentitled groups consistently
	/// across the main app and its extensions.
	static func preferredSharedKeychainGroup(mainSigned: [String: Any], extensionSigned: [[String: Any]]) -> String? {
		let mainGroups = strings(mainSigned["keychain-access-groups"]).filter { !$0.contains("*") }
		if !extensionSigned.isEmpty {
			let extSets = extensionSigned.map { Set(strings($0["keychain-access-groups"])) }
			for group in mainGroups {
				if extSets.contains(where: { $0.contains(group) }) {
					return group
				}
			}
		}
		if let first = mainGroups.first { return first }
		if let appID = mainSigned["application-identifier"] as? String, !appID.isEmpty, !appID.contains("*") {
			return appID
		}
		return nil
	}

	/// Capabilities the compatibility helper knows how to soften, in a stable order.
	/// Anything else that was removed is still recorded, but left alone.
	static func compatibilityShims(for stripped: [String]) -> [String] {
		var found = Set<String>()
		for key in stripped {
			switch key {
			case "com.apple.developer.siri":
				found.insert("siri")
			case "com.apple.security.application-groups":
				found.insert("app-groups")
			case "aps-environment":
				found.insert("push")
			case "com.apple.developer.icloud-services",
			     "com.apple.developer.icloud-container-identifiers",
			     "com.apple.developer.icloud-container-environment",
			     "com.apple.developer.ubiquity-container-identifiers",
			     "com.apple.developer.ubiquity-kvstore-identifier":
				found.insert("icloud")
			default:
				break
			}
		}
		return ["siri", "app-groups", "push", "icloud"].filter { found.contains($0) }
	}

	/// Short name for the sign result and the app details screen.
	static func displayName(forEntitlement key: String) -> String {
		switch key {
		case "com.apple.developer.siri": return "Siri"
		case "com.apple.security.application-groups": return "App Groups"
		case "aps-environment": return "Push Notifications"
		case "com.apple.developer.icloud-services": return "iCloud"
		case "com.apple.developer.icloud-container-identifiers": return "iCloud Containers"
		case "com.apple.developer.icloud-container-environment": return "iCloud Environment"
		case "com.apple.developer.ubiquity-container-identifiers": return "iCloud Documents"
		case "com.apple.developer.ubiquity-kvstore-identifier": return "iCloud Key-Value Store"
		case "com.apple.developer.healthkit", "com.apple.developer.healthkit.access": return "Health"
		case "com.apple.developer.homekit": return "HomeKit"
		case "com.apple.developer.associated-domains": return "Associated Domains"
		case "com.apple.developer.networking.wifi-info": return "Wi-Fi Information"
		case "com.apple.developer.networking.HotspotConfiguration": return "Hotspot"
		case "com.apple.developer.networking.networkextension": return "Network Extensions"
		case "com.apple.developer.networking.vpn.api": return "VPN"
		case "com.apple.developer.kernel.extended-virtual-addressing": return "Extended Virtual Addressing"
		case "com.apple.developer.kernel.increased-memory-limit": return "Increased Memory Limit"
		case "com.apple.developer.applesignin": return "Sign in with Apple"
		case "com.apple.developer.in-app-payments": return "Apple Pay"
		case "com.apple.developer.nfc.readersession.formats": return "NFC"
		case "com.apple.developer.weatherkit": return "WeatherKit"
		case "com.apple.developer.ClassKit-environment": return "ClassKit"
		case "inter-app-audio": return "Inter-App Audio"
		default:
			let prefix = "com.apple.developer."
			if key.hasPrefix(prefix) { return String(key.dropFirst(prefix.count)) }
			return key
		}
	}

	/// In-place replacement of keychain group strings (UTF-8 and UTF-16LE) under `directory`.
	/// Only the 10-character team prefix changes, so Mach-O offsets stay valid.
	static func patchKeychainGroups(in directory: URL, groups: [String], teamID: String) {
		let pairs = replacementPairs(groups: groups, teamID: teamID)
		guard !pairs.isEmpty else { return }
		let fm = FileManager.default
		guard let en = fm.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { return }
		while let url = en.nextObject() as? URL {
			if url.lastPathComponent == "_CodeSignature" {
				en.skipDescendants()
				continue
			}
			if url.lastPathComponent == "embedded.mobileprovision" { continue }
			let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
			guard values?.isRegularFile != false else { continue }
			let size = values?.fileSize ?? 0
			if size == 0 || size > 64 * 1024 * 1024 { continue }
			guard let data = try? Data(contentsOf: url) else { continue }
			let patched = replacing(data, pairs)
			if patched != data { try? patched.write(to: url, options: .atomic) }
		}
	}

	static func replacementPairs(groups: [String], teamID: String) -> [(Data, Data)] {
		var pairs: [(Data, Data)] = []
		var seen = Set<Data>()
		for group in groups {
			guard let prefix = teamPrefix(of: group), prefix != teamID else { continue }
			let swapped = swapTeam(group, to: teamID)
			guard swapped.utf8.count == group.utf8.count else { continue }
			let old8 = Data(group.utf8)
			let new8 = Data(swapped.utf8)
			if seen.insert(old8).inserted { pairs.append((old8, new8)) }
			if group.utf8.allSatisfy({ $0 < 128 }) {
				let old16 = utf16LE(group)
				let new16 = utf16LE(swapped)
				if seen.insert(old16).inserted { pairs.append((old16, new16)) }
			}
		}
		return pairs
	}

	/// Records from a developer-services list or add response. Accepts the nested shape
	/// (`applicationGroupList` / `applicationGroup`) and the flat shape (`identifier` + portal id).
	static func portalRecords(
		_ response: [String: Any],
		listKeys: [String],
		nestedKey: String,
		identifierKeys: [String],
		portalIDKeys: [String]
	) -> [(portalID: String, identifier: String)] {
		var lists: [[String: Any]] = []
		for key in listKeys {
			if let list = response[key] as? [[String: Any]] {
				lists = list
				break
			}
			if let list = response[key] as? [Any] {
				lists = list.compactMap { $0 as? [String: Any] }
				break
			}
		}
		if lists.isEmpty {
			if let nested = response[nestedKey] as? [String: Any] { lists = [nested] }
			else { lists = [response] }
		}
		var out: [(portalID: String, identifier: String)] = []
		for item in lists {
			let dict = (item[nestedKey] as? [String: Any]) ?? item
			guard let identifier = firstString(dict, identifierKeys), let portal = firstString(dict, portalIDKeys) else { continue }
			if !out.contains(where: { $0.portalID == portal && $0.identifier == identifier }) {
				out.append((portal, identifier))
			}
		}
		return out
	}

	static func applicationGroupRecords(_ response: [String: Any]) -> [(portalID: String, identifier: String)] {
		portalRecords(response, listKeys: ["applicationGroupList", "applicationGroups"], nestedKey: "applicationGroup", identifierKeys: ["applicationGroupIdentifier", "identifier"], portalIDKeys: ["applicationGroupId", "applicationGroup", "id"])
	}

	static func cloudContainerRecords(_ response: [String: Any]) -> [(portalID: String, identifier: String)] {
		portalRecords(response, listKeys: ["cloudContainerList", "cloudContainers"], nestedKey: "cloudContainer", identifierKeys: ["identifier", "cloudContainerIdentifier"], portalIDKeys: ["cloudContainerId", "cloudContainer", "id"])
	}

	// MARK: - Matching

	static func value(_ value: String, matches pattern: String) -> Bool {
		if pattern == value || pattern == "*" { return true }
		guard pattern.contains("*") else { return false }
		let parts = pattern.split(separator: "*", omittingEmptySubsequences: false).map(String.init)
		var rest = Substring(value)
		guard let first = parts.first else { return false }
		if !first.isEmpty {
			guard rest.hasPrefix(first) else { return false }
			rest = rest.dropFirst(first.count)
		}
		if parts.count > 2 {
			for part in parts.dropFirst().dropLast() where !part.isEmpty {
				guard let range = rest.range(of: part) else { return false }
				rest = rest[range.upperBound...]
			}
		}
		if let last = parts.last, !last.isEmpty {
			guard rest.hasSuffix(last) else { return false }
		}
		return true
	}

	static func strings(_ value: Any?) -> [String] {
		if let list = value as? [String] { return list }
		if let list = value as? [Any] { return list.compactMap { $0 as? String } }
		if let list = value as? NSArray { return list.compactMap { $0 as? String } }
		if let one = value as? String { return [one] }
		return []
	}

	// MARK: - Private

	private static func applicationIdentifier(teamID: String, signedBundleID: String, profileValue: String) -> String {
		let composed = teamID.isEmpty ? signedBundleID : teamID + "." + signedBundleID
		if value(composed, matches: profileValue) { return composed }
		return profileValue
	}

	private static func keychainGroups(original: [String], profile: [String], originalBundleID: String, signedBundleID: String, teamID: String) -> [String] {
		var out: [String] = []
		func add(_ candidate: String) {
			guard !candidate.isEmpty, !out.contains(candidate) else { return }
			guard profile.contains(where: { value(candidate, matches: $0) }) else { return }
			out.append(candidate)
		}
		add(teamID + "." + signedBundleID)
		for group in original {
			let swapped = swapTeam(group, to: teamID)
			add(swapped)
			add(mapKeychainGroup(group, originalBundleID: originalBundleID, signedBundleID: signedBundleID, teamID: teamID))
		}
		for pattern in profile where pattern.contains("*") { add(pattern) }
		return out
	}

	private static func rewriteList(
		_ key: String,
		in result: inout [String: Any],
		profile: [String: Any],
		original: [String: Any],
		originalBundleID: String,
		signedBundleID: String,
		teamID: String,
		forceUnique: Bool
	) {
		let patterns = optionalStrings(profile[key])
		guard let patterns else { return }
		let originalValues = strings(original[key])
		// The binary didn't ask for this entitlement; leave whatever the profile already grants.
		guard !originalValues.isEmpty else { return }
		var mapped = registerableIdentifiers(originalValues, originalBundleID: originalBundleID, signedBundleID: signedBundleID, teamID: teamID, forceUnique: forceUnique)
		// 2.13.31: when the profile grants the app's own group name (for example group.beeper.chat.ios on a
		// developer profile that lists it), keep that name instead of dropping the group because the
		// team-suffixed name isn't in the profile.
		for (index, value) in originalValues.enumerated() where index < mapped.count {
			let candidate = mapped[index]
			if !patterns.contains(where: { self.value(candidate, matches: $0) }),
			   patterns.contains(where: { self.value(value, matches: $0) }) {
				mapped[index] = value
			}
		}
		let allowed = mapped.filter { candidate in patterns.contains(where: { value(candidate, matches: $0) }) }
		if allowed.isEmpty {
			result.removeValue(forKey: key)
		} else {
			result[key] = allowed
		}
	}

	private static func optionalStrings(_ value: Any?) -> [String]? {
		if value == nil { return nil }
		let list = strings(value)
		return list.isEmpty ? nil : list
	}

	private static func swapTeam(_ value: String, to teamID: String) -> String {
		guard let prefix = teamPrefix(of: value), prefix != teamID, !teamID.isEmpty else { return value }
		return teamID + value.dropFirst(prefix.count)
	}

	private static func replacingBundle(_ value: String, original: String, signed: String) -> String {
		guard original != signed, !original.isEmpty, value.contains(original), !value.contains(signed) else { return value }
		return value.replacingOccurrences(of: original, with: signed)
	}

	private static func parsePlist(_ data: Data) -> [String: Any]? {
		try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
	}

	private static func slicePlist(_ data: Data) -> Data? {
		guard let start = data.range(of: Data("<?xml".utf8)) else { return nil }
		return data.subdata(in: start.lowerBound..<data.endIndex)
	}

	private static func provisionParts(_ plist: [String: Any]) -> (teamID: String, entitlements: [String: Any])? {
		let teams = strings(plist["TeamIdentifier"])
		let entitlements = dictionary(plist["Entitlements"]) ?? [:]
		let team = teams.first ?? (entitlements["com.apple.developer.team-identifier"] as? String) ?? ""
		guard !team.isEmpty else { return nil }
		return (team, entitlements)
	}

	private static func dictionary(_ value: Any?) -> [String: Any]? {
		if let dict = value as? [String: Any] { return dict }
		if let dict = value as? NSDictionary {
			var out: [String: Any] = [:]
			for (key, val) in dict {
				if let key = key as? String { out[key] = val }
			}
			return out
		}
		return nil
	}

	private static func firstString(_ dict: [String: Any], _ keys: [String]) -> String? {
		for key in keys {
			if let s = dict[key] as? String, !s.isEmpty { return s }
		}
		return nil
	}

	private static func replacing(_ data: Data, _ pairs: [(Data, Data)]) -> Data {
		var current = data
		for (old, new) in pairs {
			guard old.count == new.count, !old.isEmpty else { continue }
			var out = Data()
			var index = current.startIndex
			while index < current.endIndex {
				if let found = find(old, in: current, from: index) {
					out.append(current[index..<found])
					out.append(new)
					index = current.index(found, offsetBy: old.count)
				} else {
					out.append(current[index..<current.endIndex])
					break
				}
			}
			current = out
		}
		return current
	}

	private static func find(_ needle: Data, in haystack: Data, from start: Data.Index) -> Data.Index? {
		guard !needle.isEmpty, haystack.count - start >= needle.count else { return nil }
		var index = start
		let last = haystack.index(haystack.endIndex, offsetBy: -needle.count)
		while index <= last {
			if haystack[index..<haystack.index(index, offsetBy: needle.count)] == needle { return index }
			index = haystack.index(after: index)
		}
		return nil
	}

	private static func utf16LE(_ string: String) -> Data {
		var data = Data()
		for byte in string.utf8 {
			data.append(byte)
			data.append(0)
		}
		return data
	}
}
