//
//  DeveloperServicesClient.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Protocol logic ported to Swift from Impactor's plume_core / omnisette
//  (https://github.com/claration/impactor, MPL-2.0, (c) Samara M and contributors).
//  This file is also made available under the Mozilla Public License 2.0;
//  see docs/licences/MPL-2.0.txt.
//  Xcode's developer services (QH65B2) endpoints: teams, devices, certs, App IDs, profiles.
//

import Foundation

struct DevTeam: Hashable { let teamID: String; let name: String; let type: String; let isFree: Bool }
struct DevCert { let serial: String; let machineName: String?; let content: Data? }
struct DevDevice: Hashable, Identifiable {
	let name: String
	let udid: String
	var id: String { udid.lowercased() }
}
struct DevAppID { let appIDID: String; let identifier: String }
/// What listAppIds.action says about a free team's App ID allowance.
struct DevAppIDQuota { let limit: Int; let available: Int?; let expirations: [Date] }

final class DeveloperServicesClient {
	let adsid: String
	let xcodeToken: String
	private let anisette = AnisetteProvider.shared

	init(adsid: String, xcodeToken: String) {
		self.adsid = adsid
		self.xcodeToken = xcodeToken
	}

	private func send(_ path: String, _ body: [String: Any] = [:]) async throws -> [String: Any] {
		var req = URLRequest(url: URL(string: "https://developerservices2.apple.com/services/QH65B2/" + path)!)
		req.httpMethod = "POST"
		req.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
		req.setValue("text/x-xml-plist", forHTTPHeaderField: "Accept")
		req.setValue("en-us", forHTTPHeaderField: "Accept-Language")
		req.setValue("Xcode", forHTTPHeaderField: "User-Agent")
		req.setValue(adsid, forHTTPHeaderField: "X-Apple-I-Identity-Id")
		req.setValue(xcodeToken, forHTTPHeaderField: "X-Apple-GS-Token")
		for (k, v) in try await anisette.headers(cpd: false, clientInfo: true, appInfo: true) {
			req.setValue(v, forHTTPHeaderField: k)
		}
		req.setValue(await anisette.locale(), forHTTPHeaderField: "X-Apple-Locale")
		var b = body
		b["requestId"] = UUID().uuidString.uppercased()
		req.httpBody = try PropertyListSerialization.data(fromPropertyList: b, format: .xml, options: 0)
		let (data, resp) = try await URLSession.shared.data(for: req)
		guard let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
			throw AppleIDError.http((resp as? HTTPURLResponse)?.statusCode ?? 0, "Developer services returned an unreadable response")
		}
		let code = (dict["resultCode"] as? NSNumber)?.intValue ?? 0
		if code != 0 {
			let msg = (dict["userString"] as? String) ?? (dict["resultString"] as? String) ?? "Unknown error"
			throw AppleIDError.developer(code, msg)
		}
		return dict
	}

	func listTeams() async throws -> [DevTeam] {
		let res = try await send("listTeams.action")
		return ((res["teams"] as? [[String: Any]]) ?? []).compactMap {
			guard let id = $0["teamId"] as? String else { return nil }
			return DevTeam(teamID: id, name: ($0["name"] as? String) ?? id, type: ($0["type"] as? String) ?? "", isFree: ($0["xcodeFreeOnly"] as? Bool) ?? false)
		}
	}

	func listDevices(teamID: String) async throws -> [DevDevice] {
		let res = try await send("ios/listDevices.action", ["teamId": teamID])
		return ((res["devices"] as? [[String: Any]]) ?? []).compactMap {
			guard let udid = $0["deviceNumber"] as? String else { return nil }
			return DevDevice(name: ($0["name"] as? String) ?? udid, udid: udid)
		}
	}

	func ensureDevice(teamID: String, name: String, udid: String) async throws {
		let res = try await send("ios/listDevices.action", ["teamId": teamID])
		let devices = (res["devices"] as? [[String: Any]]) ?? []
		if devices.contains(where: { ($0["deviceNumber"] as? String)?.lowercased() == udid.lowercased() }) { return }
		_ = try await send("ios/addDevice.action", ["teamId": teamID, "name": name, "deviceNumber": udid])
	}

	func listCerts(teamID: String) async throws -> [DevCert] {
		let res = try await send("ios/listAllDevelopmentCerts.action", ["teamId": teamID])
		return ((res["certificates"] as? [[String: Any]]) ?? []).compactMap {
			guard let serial = $0["serialNumber"] as? String else { return nil }
			return DevCert(serial: serial, machineName: $0["machineName"] as? String, content: $0["certContent"] as? Data)
		}
	}

	func revokeCert(teamID: String, serial: String) async throws {
		_ = try await send("ios/revokeDevelopmentCert.action", ["teamId": teamID, "serialNumber": serial])
	}

	/// Returns the new certificate's serial number.
	func submitCSR(teamID: String, csrPEM: String, machineName: String) async throws -> String {
		let res = try await send("ios/submitDevelopmentCSR.action", [
			"teamId": teamID,
			"csrContent": csrPEM,
			"machineId": UUID().uuidString.uppercased(),
			"machineName": machineName
		])
		guard let req = res["certRequest"] as? [String: Any], let serial = req["serialNum"] as? String else {
			throw AppleIDError.parse("certRequest")
		}
		return serial
	}

	/// Reads the App ID allowance from ios/listAppIds.action. The response carries top-level `maxQuantity` and
	/// `availableQuantity`, and each App ID on a free team has an `expirationDate` (its creation + 7 days).
	func appIDQuota(teamID: String) async throws -> DevAppIDQuota {
		let res = try await send("ios/listAppIds.action", ["teamId": teamID])
		let now = Date()
		let expirations = ((res["appIds"] as? [[String: Any]]) ?? [])
			.compactMap { $0["expirationDate"] as? Date }
			.filter { $0 > now }
			.sorted()
		let limit = (res["maxQuantity"] as? NSNumber)?.intValue ?? 10
		let available = (res["availableQuantity"] as? NSNumber)?.intValue
		return DevAppIDQuota(limit: limit > 0 ? limit : 10, available: available, expirations: expirations)
	}

	func ensureAppID(teamID: String, name: String, identifier: String) async throws -> DevAppID {
		let res = try await send("ios/listAppIds.action", ["teamId": teamID])
		for app in (res["appIds"] as? [[String: Any]]) ?? [] {
			if let id = app["identifier"] as? String, id == identifier, let appIDID = app["appIdId"] as? String {
				return DevAppID(appIDID: appIDID, identifier: id)
			}
		}
		let cleanName = String(name.filter { $0.isASCII && $0.isLetter }.prefix(48))
		let added = try await send("ios/addAppId.action", [
			"teamId": teamID,
			"name": cleanName.isEmpty ? "AssignApp" : cleanName,
			"identifier": identifier
		])
		guard let app = added["appId"] as? [String: Any], let appIDID = app["appIdId"] as? String else {
			throw AppleIDError.parse("appId")
		}
		return DevAppID(appIDID: appIDID, identifier: identifier)
	}

	func downloadProfile(teamID: String, appIDID: String) async throws -> Data {
		let res = try await send("ios/downloadTeamProvisioningProfile.action", ["teamId": teamID, "appIdId": appIDID])
		guard let profile = res["provisioningProfile"] as? [String: Any], let encoded = profile["encodedProfile"] as? Data else {
			throw AppleIDError.parse("provisioningProfile")
		}
		return encoded
	}

	/// Creates any missing app groups and returns their portal ids. Identifiers the team refuses are skipped.
	func ensureApplicationGroups(teamID: String, identifiers: [String]) async throws -> [String] {
		try await ensureRecords(teamID: teamID, identifiers: identifiers, list: "ios/listApplicationGroups.action", add: "ios/addApplicationGroup.action", read: ResignEntitlements.applicationGroupRecords)
	}

	func enableAppGroups(teamID: String, appIDID: String) async throws {
		_ = try await send("ios/updateAppId.action", ["teamId": teamID, "appIdId": appIDID, "APG3427HIY": true])
	}

	func assignApplicationGroups(teamID: String, appIDID: String, portalIDs: [String]) async throws {
		guard !portalIDs.isEmpty else { return }
		_ = try await send("ios/assignApplicationGroupToAppId.action", ["teamId": teamID, "appIdId": appIDID, "applicationGroups": portalIDs])
	}

	/// Creates any missing iCloud containers and returns their portal ids.
	func ensureCloudContainers(teamID: String, identifiers: [String]) async throws -> [String] {
		try await ensureRecords(teamID: teamID, identifiers: identifiers, list: "ios/listCloudContainers.action", add: "ios/addCloudContainer.action", read: ResignEntitlements.cloudContainerRecords)
	}

	func enableICloud(teamID: String, appIDID: String) async throws {
		_ = try await send("ios/updateAppId.action", ["teamId": teamID, "appIdId": appIDID, "iCloud": true])
	}

	func assignCloudContainers(teamID: String, appIDID: String, portalIDs: [String]) async throws {
		guard !portalIDs.isEmpty else { return }
		_ = try await send("ios/assignCloudContainerToAppId.action", ["teamId": teamID, "appIdId": appIDID, "cloudContainers": portalIDs])
	}

	private func ensureRecords(
		teamID: String,
		identifiers: [String],
		list: String,
		add: String,
		read: ([String: Any]) -> [(portalID: String, identifier: String)]
	) async throws -> [String] {
		var wanted: [String] = []
		for identifier in identifiers where !identifier.isEmpty && !wanted.contains(identifier) { wanted.append(identifier) }
		var known: [String: String] = [:]
		if let listed = try? await send(list, ["teamId": teamID]) {
			for record in read(listed) { known[record.identifier] = record.portalID }
		}
		var portalIDs: [String] = []
		var lastError: Error?
		for identifier in wanted.prefix(15) {
			if let existing = known[identifier] {
				portalIDs.append(existing)
				continue
			}
			do {
				let created = try await send(add, ["teamId": teamID, "identifier": identifier, "name": Self.portalName(identifier)])
				guard let portal = read(created).first(where: { $0.identifier == identifier })?.portalID ?? read(created).first?.portalID else {
					continue
				}
				known[identifier] = portal
				portalIDs.append(portal)
			} catch {
				lastError = error
			}
		}
		if portalIDs.isEmpty, let lastError { throw lastError }
		return portalIDs
	}

	/// Apple accepts letters, digits and spaces in these names.
	private static func portalName(_ identifier: String) -> String {
		let tail = identifier.split(separator: ".").suffix(3).joined(separator: " ")
		let cleaned = String(tail.map { ch -> Character in
			(ch.isASCII && (ch.isLetter || ch.isNumber || ch == " ")) ? ch : " "
		})
		let trimmed = cleaned.split(separator: " ").joined(separator: " ")
		let name = trimmed.isEmpty ? "Assign" : "Assign " + trimmed
		return String(name.prefix(48))
	}
}
