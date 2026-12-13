//
//  GSAClient.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Protocol logic ported to Swift from Impactor's plume_core / omnisette
//  (https://github.com/claration/impactor, MPL-2.0, (c) Samara M and contributors).
//  This file is also made available under the Mozilla Public License 2.0;
//  see docs/licences/MPL-2.0.txt.
//  Apple ID sign-in against GrandSlam (gsa.apple.com), with trusted-device and SMS 2FA.
//  Passwords and tokens are never logged.
//

import Foundation

enum AppleIDError: Error, LocalizedError {
	case auth(Int, String)
	case http(Int, String)
	case parse(String)
	case unsupportedStep(String)
	case badCode
	case cancelled
	case notSignedIn
	case noUDID
	case noTeam
	case developer(Int, String)
	case twoFactorRequired
	case sessionExpired
	case retryLater(Int)

	var errorDescription: String? {
		switch self {
		case .auth(let c, let m): return "Apple ID sign-in failed (\(c)): \(m)"
		case .http(let c, let m): return "\(m) (HTTP \(c))"
		case .parse(let m): return "Unexpected response from Apple: \(m)"
		case .unsupportedStep(let s): return "Apple asked for an extra sign-in step Assign can't do yet (\(s)). Sign in once at appleid.apple.com, then try again."
		case .badCode: return "That verification code was not accepted."
		case .cancelled: return "Sign-in was cancelled."
		case .notSignedIn: return "Sign in with your Apple ID first (Settings → Apple ID)."
		case .noUDID: return "Assign doesn't know this device's UDID yet. Import a pairing file or enter the UDID in Settings → Apple ID."
		case .noTeam: return "This Apple ID has no developer team."
		case .developer(let c, let m): return "Apple developer services error (\(c)): \(m)"
		case .twoFactorRequired: return "Apple needs a verification code. Open Assign and sign in to your Apple ID again."
		case .sessionExpired: return "Your Apple ID session has expired. Open Settings › Apple ID and sign in again."
		case .retryLater(let s): return "Sign-in failed a moment ago. To protect your Apple ID from being locked, wait \(s) second\(s == 1 ? "" : "s") before trying again."
		}
	}
}

struct TrustedPhoneNumber: Decodable, Hashable {
	let numberWithDialCode: String
	let id: Int
}

enum TwoFactorMethod { case device, sms }

struct TwoFactorRequest {
	let method: TwoFactorMethod
	let phoneNumbers: [TrustedPhoneNumber]
}

enum TwoFactorAction {
	case submit(String)
	case sendSMS(Int)
}

/// Result of a successful GrandSlam sign-in.
struct GSASession: Codable {
	var appleID: String
	var adsid: String
	var idmsToken: String
	var sessionKey: Data
	var c: Data
	var firstName: String?
	var lastName: String?
}

final class GSAClient {
	private let endpoint = URL(string: "https://gsa.apple.com/grandslam/GsService2")!
	private let anisette = AnisetteProvider.shared

	private enum State {
		case loggedIn
		case needsDevice2FA
		case needs2FAVerification
		case needsSMS2FA
		case needsSMS2FAVerification(phoneID: Int)
		case needsLogin
		case extra(String)
	}

	private var spd: [String: Any] = [:]
	/// 2FA headers exactly as sent when the current code was requested, reused to submit that code.
	private var deviceCodeHeaders: [String: String]?
	private var smsCodeHeaders: [String: String]?
	private var deviceCodeRequested = false
	private var smsCodeRequested = false

	// MARK: Public
	func login(
		username: String,
		password: String,
		twoFactor: @escaping (TwoFactorRequest) async throws -> TwoFactorAction
	) async throws -> GSASession {
		var state = try await loginEmailPass(username: username, password: password)
		var phones: [TrustedPhoneNumber] = []

		func loadPhones() async {
			if phones.isEmpty, let p = try? await authExtras() { phones = p }
		}

		var rounds = 0
		var verifiedCode = false
		while rounds < 12 {
			rounds += 1
			switch state {
			case .loggedIn:
				return try makeSession()
			case .extra(let step):
				if pet() != nil { return try makeSession() }
				throw AppleIDError.unsupportedStep(step)
			case .needsLogin:
				state = try await loginEmailPass(username: username, password: password)
			case .needsDevice2FA:
				// Never push another code to the user's devices on our own.
				guard !deviceCodeRequested else { throw AppleIDError.unsupportedStep("repeated two-factor request") }
				deviceCodeRequested = true
				try await sendDevice2FA()
				await loadPhones()
				state = .needs2FAVerification
			case .needs2FAVerification:
				await loadPhones()
				switch try await twoFactor(TwoFactorRequest(method: .device, phoneNumbers: phones)) {
				case .submit(let code):
					state = try await verifyDevice2FA(code)
					verifiedCode = true
				case .sendSMS(let id): state = try await sendSMS2FA(phoneID: id)
				}
			case .needsSMS2FA:
				guard !smsCodeRequested else { throw AppleIDError.unsupportedStep("repeated SMS request") }
				smsCodeRequested = true
				await loadPhones()
				state = try await sendSMS2FA(phoneID: phones.first?.id ?? 1)
			case .needsSMS2FAVerification(let id):
				switch try await twoFactor(TwoFactorRequest(method: .sms, phoneNumbers: phones)) {
				case .submit(let code):
					state = try await verifySMS2FA(code, phoneID: id)
					verifiedCode = true
				case .sendSMS(let other): state = try await sendSMS2FA(phoneID: other)
				}
			}
			// After a correct code, the password step runs once more. If Apple asks for 2FA again,
			// stop instead of asking for (or sending) more codes.
			if verifiedCode {
				switch state {
				case .needsDevice2FA, .needs2FAVerification, .needsSMS2FA, .needsSMS2FAVerification:
					throw AppleIDError.unsupportedStep("two-factor again after a correct code")
				default: break
				}
			}
		}
		throw AppleIDError.auth(-1, "Too many sign-in steps")
	}

	/// Requests an app token (e.g. com.apple.gs.xcode.auth) for a signed-in session.
	func appToken(_ app: String, session: GSASession) async throws -> String {
		let checksum = AppleIDCrypto.hmacSHA256(
			key: Array(session.sessionKey),
			Array("apptokens".utf8), Array(session.adsid.utf8), Array(app.utf8)
		)
		let cpd = try await anisette.headers(cpd: true, clientInfo: false, appInfo: false)
		let body: [String: Any] = [
			"app": [app],
			"c": session.c,
			"cpd": cpd,
			"o": "apptokens",
			"t": session.idmsToken,
			"u": session.adsid,
			"checksum": Data(checksum)
		]
		let res = try await gsaPost(body)
		try checkStatus(res)
		guard let et = res["et"] as? Data else { throw AppleIDError.parse("et") }
		let plain = try AppleIDCrypto.decryptAppToken(Array(et), sessionKey: Array(session.sessionKey))
		guard
			let dict = try PropertyListSerialization.propertyList(from: Data(plain), format: nil) as? [String: Any],
			let t = dict["t"] as? [String: Any],
			let entry = t[app] as? [String: Any],
			let token = entry["token"] as? String
		else { throw AppleIDError.parse("app token") }
		return token
	}

	// MARK: SRP
	private func loginEmailPass(username rawUser: String, password: String) async throws -> State {
		// Sent exactly as typed (trimmed), the same string in init, complete and H(I), like the web signer and Impactor.
		let username = rawUser.trimmingCharacters(in: .whitespacesAndNewlines)
		let srp = GSASRPClient()
		let cpd = try await anisette.headers(cpd: true, clientInfo: false, appInfo: false)

		let initRes = try await gsaPost([
			"A2k": Data(srp.A),
			"cpd": cpd,
			"o": "init",
			"ps": ["s2k", "s2k_fo"],
			"u": username
		])
		try checkStatus(initRes)
		guard
			let salt = initRes["s"] as? Data,
			let b = initRes["B"] as? Data,
			let iters = (initRes["i"] as? NSNumber)?.intValue,
			let c = initRes["c"] as? String
		else { throw AppleIDError.parse("init response") }
		let proto = (initRes["sp"] as? String) ?? "s2k"

		let p = try GSASRPClient.derivePassword(password, salt: Array(salt), iterations: iters, protocolName: proto)
		guard let proof = srp.process(username: username, derivedPassword: p, salt: Array(salt), serverB: Array(b)) else {
			throw AppleIDError.auth(-1, "Invalid server challenge")
		}

		let res = try await gsaPost([
			"M1": Data(proof.M1),
			"c": c,
			"cpd": cpd,
			"o": "complete",
			"u": username
		])
		try checkStatus(res)
		guard let m2 = res["M2"] as? Data, Array(m2) == proof.expectedM2 else {
			throw AppleIDError.auth(-1, "Server proof did not verify")
		}
		guard let spdEnc = res["spd"] as? Data else { throw AppleIDError.parse("spd") }
		let key = AppleIDCrypto.hmacSHA256(key: proof.K, Array("extra data key:".utf8))
		let iv = Array(AppleIDCrypto.hmacSHA256(key: proof.K, Array("extra data iv:".utf8)).prefix(16))
		let plain = try AppleIDCrypto.aes256CBCDecrypt(key: key, iv: iv, data: Array(spdEnc))
		guard var spd = try PropertyListSerialization.propertyList(from: Data(plain), format: nil) as? [String: Any] else {
			throw AppleIDError.parse("spd plist")
		}
		if spd["appleId"] == nil { spd["appleId"] = username }
		self.spd = spd

		let status = res["Status"] as? [String: Any] ?? [:]
		if let au = status["au"] as? String {
			switch au {
			case "trustedDeviceSecondaryAuth": return .needsDevice2FA
			case "secondaryAuth": return .needsSMS2FA
			default: return .extra(au)
			}
		}
		if (status["hsc"] as? NSNumber)?.intValue == 409 { return .needs2FAVerification }
		return .loggedIn
	}

	private func pet() -> String? {
		guard let t = spd["t"] as? [String: Any], let p = t["com.apple.gs.idms.pet"] as? [String: Any] else { return nil }
		return p["token"] as? String
	}

	private func makeSession() throws -> GSASession {
		guard
			let adsid = spd["adsid"] as? String,
			let token = spd["GsIdmsToken"] as? String,
			let sk = spd["sk"] as? Data,
			let c = spd["c"] as? Data
		else { throw AppleIDError.parse("session data") }
		return GSASession(
			appleID: (spd["appleId"] as? String) ?? "",
			adsid: adsid, idmsToken: token, sessionKey: sk, c: c,
			firstName: spd["fn"] as? String, lastName: spd["ln"] as? String
		)
	}

	// MARK: 2FA
	private func twoFactorHeaders(json: Bool) async throws -> [String: String] {
		guard let adsid = spd["adsid"] as? String, let token = spd["GsIdmsToken"] as? String else {
			throw AppleIDError.parse("2FA identity")
		}
		var h = try await anisette.headers(cpd: false, clientInfo: true, appInfo: true)
		h["Content-Type"] = json ? "application/json" : "text/x-xml-plist"
		h["Accept"] = json ? "application/json" : "text/x-xml-plist"
		h["User-Agent"] = "Xcode"
		h["Accept-Language"] = "en-us"
		h["X-Apple-Identity-Token"] = Data("\(adsid):\(token)".utf8).base64EncodedString()
		h["Loc"] = await anisette.locale()
		return h
	}

	private func request(_ url: String, method: String, headers: [String: String], body: Data? = nil) async throws -> (Data, Int) {
		var req = URLRequest(url: URL(string: url)!)
		req.httpMethod = method
		for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
		req.httpBody = body
		let (data, resp) = try await URLSession.shared.data(for: req)
		return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
	}

	private func sendDevice2FA() async throws {
		let h = try await twoFactorHeaders(json: false)
		deviceCodeHeaders = h
		let (_, code) = try await request("https://gsa.apple.com/auth/verify/trusteddevice", method: "GET", headers: h)
		guard (200..<300).contains(code) else { throw AppleIDError.http(code, "Couldn't send the code to your devices") }
	}

	/// Keeps only the digits of a typed or pasted code (drops spaces, dashes and invisible characters).
	static func cleanCode(_ code: String) -> String {
		String(code.filter { $0.isASCII && $0.isNumber })
	}

	private func authExtras() async throws -> [TrustedPhoneNumber] {
		var h = try await twoFactorHeaders(json: true)
		h["Accept"] = "application/json"
		let (data, _) = try await request("https://gsa.apple.com/auth", method: "GET", headers: h)
		struct Extras: Decodable { let trustedPhoneNumbers: [TrustedPhoneNumber]? }
		return (try JSONDecoder().decode(Extras.self, from: data)).trustedPhoneNumbers ?? []
	}

	private func verifyDevice2FA(_ rawCode: String) async throws -> State {
		let code = GSAClient.cleanCode(rawCode)
		// Same identity token and anisette session as the request that asked for this code.
		var h: [String: String]
		if let saved = deviceCodeHeaders { h = saved } else { h = try await twoFactorHeaders(json: false) }
		h["security-code"] = code
		let (data, _) = try await request("https://gsa.apple.com/grandslam/GsService2/validate", method: "GET", headers: h)
		guard let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
			throw AppleIDError.badCode
		}
		try checkStatus(dict)
		return .needsLogin
	}

	private func sendSMS2FA(phoneID: Int) async throws -> State {
		let h = try await twoFactorHeaders(json: true)
		smsCodeHeaders = h
		let body = try JSONSerialization.data(withJSONObject: ["phoneNumber": ["id": phoneID], "mode": "sms"])
		let (_, code) = try await request("https://gsa.apple.com/auth/verify/phone", method: "PUT", headers: h, body: body)
		guard (200..<300).contains(code) else { throw AppleIDError.http(code, "Couldn't send the SMS code") }
		return .needsSMS2FAVerification(phoneID: phoneID)
	}

	private func verifySMS2FA(_ rawCode: String, phoneID: Int) async throws -> State {
		let code = GSAClient.cleanCode(rawCode)
		let h: [String: String]
		if let saved = smsCodeHeaders { h = saved } else { h = try await twoFactorHeaders(json: true) }
		let body = try JSONSerialization.data(withJSONObject: [
			"phoneNumber": ["id": phoneID], "mode": "sms", "securityCode": ["code": code]
		])
		let (_, status) = try await request("https://gsa.apple.com/auth/verify/phone/securitycode", method: "POST", headers: h, body: body)
		guard (200..<300).contains(status) else { throw AppleIDError.badCode }
		return .needsLogin
	}

	// MARK: Transport
	private func gsaPost(_ request: [String: Any]) async throws -> [String: Any] {
		let clientInfo = try await anisette.clientInfoHeader()
		var req = URLRequest(url: endpoint)
		req.httpMethod = "POST"
		req.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
		req.setValue("*/*", forHTTPHeaderField: "Accept")
		req.setValue("akd/1.0 CFNetwork/978.0.7 Darwin/18.7.0", forHTTPHeaderField: "User-Agent")
		req.setValue(clientInfo, forHTTPHeaderField: "X-MMe-Client-Info")
		req.httpBody = try PropertyListSerialization.data(
			fromPropertyList: ["Header": ["Version": "1.0.1"], "Request": request],
			format: .xml, options: 0
		)
		let (data, resp) = try await URLSession.shared.data(for: req)
		let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
		guard (200..<300).contains(code) else { throw AppleIDError.http(code, "Apple sign-in request failed") }
		guard
			let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
			let response = dict["Response"] as? [String: Any]
		else { throw AppleIDError.parse("GSA response") }
		return response
	}

	private func checkStatus(_ res: [String: Any]) throws {
		let status = (res["Status"] as? [String: Any]) ?? res
		let ec = (status["ec"] as? NSNumber)?.intValue ?? 0
		if ec != 0 {
			throw AppleIDError.auth(ec, (status["em"] as? String) ?? "Unknown error")
		}
	}
}
