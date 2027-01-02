//
//  AnisetteProvider.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Protocol logic ported to Swift from Impactor's plume_core / omnisette
//  (https://github.com/claration/impactor, MPL-2.0, (c) Samara M and contributors).
//  This file is also made available under the Mozilla Public License 2.0;
//  see docs/licences/MPL-2.0.txt.
//  Anisette v3 (per-device provisioning through a remote server) with a v1 fallback.
//

import Foundation

enum AnisetteError: Error, LocalizedError {
	case server(String)
	case badResponse(String)

	var errorDescription: String? {
		switch self {
		case .server(let m): return "Anisette server error: \(m)"
		case .badResponse(let m): return "Unexpected anisette response: \(m)"
		}
	}
}

/// Supplies the "anisette" machine-identity headers Apple requires on GrandSlam and developer requests.
actor AnisetteProvider {
	static let shared = AnisetteProvider()
	static let defaultServerURL = "https://sidestore.io"
	static let urlDefaultsKey = "Assign.appleID.anisetteURL"
	private static let lookupClientInfo = "<MacBookPro13,2> <Mac OS X;15.2;24C101> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"

	static var serverURL: String {
		get {
			let v = UserDefaults.standard.string(forKey: urlDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			return v.isEmpty ? defaultServerURL : v
		}
		set { UserDefaults.standard.set(newValue, forKey: urlDefaultsKey) }
	}

	private struct State: Codable {
		var identifier: Data
		var adiPB: Data?
		var serverURL: String
	}

	private var cached: [String: String]?
	private var cachedAt = Date.distantPast

	/// Base headers (no client-info rewriting); refreshed after 60 s like Impactor does.
	func baseHeaders() async throws -> [String: String] {
		if let cached, Date().timeIntervalSince(cachedAt) < 60 { return cached }
		let server = AnisetteProvider.serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
		let headers: [String: String]
		do {
			headers = try await v3Headers(server: server)
		} catch let v3Error {
			let saved = AppleIDKeychain.getCodable(State.self, "anisette")
			if saved?.adiPB != nil && saved?.serverURL == server { throw v3Error }
			headers = try await v1Headers(server: server)
		}
		cached = headers
		cachedAt = Date()
		return headers
	}

	/// Drops cached headers only. The stored machine identity is kept.
	func reset() {
		cached = nil
		cachedAt = .distantPast
	}

	// MARK: v1
	private func v1Headers(server: String) async throws -> [String: String] {
		guard let url = URL(string: server) else { throw AnisetteError.server("Invalid URL") }
		let (data, _) = try await URLSession.shared.data(from: url)
		guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
			throw AnisetteError.badResponse("v1 body")
		}
		var out: [String: String] = [:]
		for (k, v) in dict { if let s = v as? String { out[k] = s } }
		guard out["X-Apple-I-MD"] != nil, out["X-Apple-I-MD-M"] != nil else {
			throw AnisetteError.badResponse("v1 missing X-Apple-I-MD")
		}
		if out["X-Apple-I-SRL-NO"] == nil || out["X-Apple-I-SRL-NO"] == "0" || out["X-Apple-I-SRL-NO"]?.isEmpty == true {
			let state = AppleIDKeychain.getCodable(State.self, "anisette") ?? State(identifier: Data(AppleIDCrypto.randomBytes(16)), adiPB: nil, serverURL: server)
			out["X-Apple-I-SRL-NO"] = AnisetteProvider.serialNumber(state.identifier)
		}
		return out
	}

	// MARK: v3
	private struct ClientInfo: Decodable { let client_info: String; let user_agent: String }

	private func v3Headers(server: String) async throws -> [String: String] {
		guard let infoURL = URL(string: server + "/v3/client_info") else { throw AnisetteError.server("Invalid URL") }
		let (infoData, _) = try await URLSession.shared.data(from: infoURL)
		let info = try JSONDecoder().decode(ClientInfo.self, from: infoData)

		// The machine identifier is created once and kept in the Keychain for good. A different anisette
		// server only needs new provisioning data (adiPB); the identifier, local user ID and device ID stay.
		var state = AppleIDKeychain.getCodable(State.self, "anisette") ?? State(identifier: Data(AppleIDCrypto.randomBytes(16)), adiPB: nil, serverURL: server)
		if state.serverURL != server {
			state = State(identifier: state.identifier, adiPB: nil, serverURL: server)
		}
		if state.adiPB == nil {
			state.adiPB = try await provision(server: server, info: info, identifier: state.identifier)
			AppleIDKeychain.setCodable(state, for: "anisette")
		}
		do {
			return try await getHeaders(server: server, info: info, state: state)
		} catch AnisetteError.server(let m) where m.contains("-45061") {
			state.adiPB = try await provision(server: server, info: info, identifier: state.identifier)
			AppleIDKeychain.setCodable(state, for: "anisette")
			return try await getHeaders(server: server, info: info, state: state)
		}
	}

	private static func localUserID(_ identifier: Data) -> String {
		AppleIDCrypto.hex(AppleIDCrypto.sha256(Array(identifier)))
	}

	private static func deviceID(_ identifier: Data) -> String {
		let b = Array(identifier)
		let uuid = UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
		return uuid.uuidString.lowercased()
	}

	private static func serialNumber(_ identifier: Data) -> String {
		let charset = Array("0123456789ABCDEFGHJKLMNPQRSTUVWXYZ")
		let hash = AppleIDCrypto.sha256(Array("srl:".utf8) + Array(identifier))
		let suffix = hash.prefix(9).map { charset[Int($0) % charset.count] }
		return "C02" + String(suffix)
	}

	private static func clientTime() -> String {
		let f = ISO8601DateFormatter()
		f.formatOptions = [.withInternetDateTime]
		return f.string(from: Date())
	}

	private func getHeaders(server: String, info: ClientInfo, state: State) async throws -> [String: String] {
		var req = URLRequest(url: URL(string: server + "/v3/get_headers")!)
		req.httpMethod = "POST"
		req.setValue("application/json", forHTTPHeaderField: "Content-Type")
		req.httpBody = try JSONSerialization.data(withJSONObject: [
			"identifier": state.identifier.base64EncodedString(),
			"adi_pb": (state.adiPB ?? Data()).base64EncodedString()
		])
		let (data, _) = try await URLSession.shared.data(for: req)
		guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
			throw AnisetteError.badResponse("get_headers")
		}
		guard (dict["result"] as? String) == "Headers",
			  let md = dict["X-Apple-I-MD"] as? String,
			  let mdm = dict["X-Apple-I-MD-M"] as? String
		else {
			throw AnisetteError.server((dict["message"] as? String) ?? "get_headers failed")
		}
		return [
			"X-Apple-I-Client-Time": AnisetteProvider.clientTime(),
			"X-Apple-I-SRL-NO": AnisetteProvider.serialNumber(state.identifier),
			"X-Apple-I-TimeZone": "UTC",
			"X-Apple-Locale": "en_US",
			"X-Apple-I-MD-RINFO": (dict["X-Apple-I-MD-RINFO"] as? String) ?? "17106176",
			"X-Apple-I-MD-LU": AnisetteProvider.localUserID(state.identifier),
			"X-Mme-Device-Id": AnisetteProvider.deviceID(state.identifier),
			"X-Apple-I-MD": md,
			"X-Apple-I-MD-M": mdm,
			"X-Mme-Client-Info": info.client_info
		]
	}

	private func appleRequest(url: URL, method: String, info: ClientInfo, clientInfo: String, identifier: Data, body: Data? = nil) -> URLRequest {
		var req = URLRequest(url: url)
		req.httpMethod = method
		req.setValue(clientInfo, forHTTPHeaderField: "X-Mme-Client-Info")
		req.setValue(info.user_agent, forHTTPHeaderField: "User-Agent")
		req.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
		req.setValue(AnisetteProvider.localUserID(identifier), forHTTPHeaderField: "X-Apple-I-MD-LU")
		req.setValue(AnisetteProvider.deviceID(identifier), forHTTPHeaderField: "X-Mme-Device-Id")
		req.setValue(AnisetteProvider.clientTime(), forHTTPHeaderField: "X-Apple-I-Client-Time")
		req.setValue("UTC", forHTTPHeaderField: "X-Apple-I-TimeZone")
		req.setValue("en_US", forHTTPHeaderField: "X-Apple-Locale")
		req.httpBody = body
		return req
	}

	private static func plistBody(_ request: [String: Any]) throws -> Data {
		try PropertyListSerialization.data(fromPropertyList: ["Header": [String: Any](), "Request": request], format: .xml, options: 0)
	}

	private static func plistResponse(_ data: Data) throws -> [String: Any] {
		guard let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
			throw AnisetteError.badResponse("plist")
		}
		return dict
	}

	private func provision(server: String, info: ClientInfo, identifier: Data) async throws -> Data {
		let lookupReq = appleRequest(
			url: URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup")!,
			method: "GET", info: info, clientInfo: AnisetteProvider.lookupClientInfo, identifier: identifier
		)
		let (lookupData, _) = try await URLSession.shared.data(for: lookupReq)
		let lookup = try AnisetteProvider.plistResponse(lookupData)
		guard let urls = lookup["urls"] as? [String: Any],
			  let startURL = (urls["midStartProvisioning"] as? String).flatMap(URL.init(string:)),
			  let endURL = (urls["midFinishProvisioning"] as? String).flatMap(URL.init(string:))
		else { throw AnisetteError.badResponse("lookup urls") }

		let wsString = (server + "/v3/provisioning_session")
			.replacingOccurrences(of: "https://", with: "wss://")
			.replacingOccurrences(of: "http://", with: "ws://")
		guard let wsURL = URL(string: wsString) else { throw AnisetteError.server("Invalid URL") }
		let task = URLSession.shared.webSocketTask(with: wsURL)
		task.resume()
		defer { task.cancel(with: .normalClosure, reason: nil) }

		func send(_ obj: [String: String]) async throws {
			let data = try JSONSerialization.data(withJSONObject: obj)
			try await task.send(.string(String(decoding: data, as: UTF8.self)))
		}

		while true {
			let message = try await task.receive()
			let text: String
			switch message {
			case .string(let s): text = s
			case .data(let d): text = String(decoding: d, as: UTF8.self)
			@unknown default: continue
			}
			guard let msg = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
				  let result = msg["result"] as? String
			else { continue }

			switch result {
			case "GiveIdentifier":
				try await send(["identifier": identifier.base64EncodedString()])
			case "GiveStartProvisioningData":
				let req = appleRequest(url: startURL, method: "POST", info: info, clientInfo: info.client_info, identifier: identifier, body: try AnisetteProvider.plistBody([:]))
				let (data, _) = try await URLSession.shared.data(for: req)
				guard let resp = try AnisetteProvider.plistResponse(data)["Response"] as? [String: Any],
					  let spim = resp["spim"] as? String
				else { throw AnisetteError.badResponse("spim") }
				try await send(["spim": spim])
			case "GiveEndProvisioningData":
				guard let cpim = msg["cpim"] as? String else { throw AnisetteError.badResponse("cpim") }
				let req = appleRequest(url: endURL, method: "POST", info: info, clientInfo: info.client_info, identifier: identifier, body: try AnisetteProvider.plistBody(["cpim": cpim]))
				let (data, _) = try await URLSession.shared.data(for: req)
				guard let resp = try AnisetteProvider.plistResponse(data)["Response"] as? [String: Any],
					  let ptm = resp["ptm"] as? String, let tk = resp["tk"] as? String
				else { throw AnisetteError.badResponse("ptm/tk") }
				try await send(["ptm": ptm, "tk": tk])
			case "ProvisioningSuccess":
				guard let adi = msg["adi_pb"] as? String, let pb = Data(base64Encoded: adi) else {
					throw AnisetteError.badResponse("adi_pb")
				}
				return pb
			case "Timeout", "InvalidIdentifier", "StartProvisioningError", "EndProvisioningError", "NonStandard":
				throw AnisetteError.server((msg["message"] as? String) ?? result)
			default:
				continue
			}
		}
	}
}

extension AnisetteProvider {
	/// Headers in the three shapes GrandSlam and developer services want (mirrors Impactor's generate_headers).
	func headers(cpd: Bool, clientInfo: Bool, appInfo: Bool) async throws -> [String: String] {
		var h = try await baseHeaders()
		var original: String?
		for key in h.keys where key.lowercased() == "x-mme-client-info" {
			original = h.removeValue(forKey: key)
		}
		if clientInfo, let original {
			var parts = original.components(separatedBy: "<")
			if parts.count > 3, let end = parts[3].firstIndex(of: ">") {
				parts[3] = "com.apple.AuthKit/1 (com.apple.akd/1.0)" + parts[3][end...]
			}
			h["X-Mme-Client-Info"] = parts.joined(separator: "<")
		}
		if appInfo {
			h["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"
			h["X-Xcode-Version"] = "11.2 (11B41)"
		}
		if cpd {
			h["bootstrap"] = "true"
			h["icscrec"] = "true"
			h["loc"] = "en_GB"
			h["pbe"] = "false"
			h["prkgen"] = "true"
			h["svct"] = "iCloud"
		}
		return h
	}

	func clientInfoHeader() async throws -> String {
		let h = try await headers(cpd: false, clientInfo: true, appInfo: false)
		return h["X-Mme-Client-Info"] ?? AnisetteProvider.lookupClientInfo
	}

	func locale() async -> String {
		(try? await baseHeaders())?["X-Apple-Locale"] ?? "en_US"
	}
}
