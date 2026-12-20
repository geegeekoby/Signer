//
//  ShieldPhoneProfile.swift
//  Assign
//
//  Assign Shield per-phone verification switch (2.13.25).
//
//  One Shield profile stays selected. It is the normal Shield, except its DNS address ends in this phone's
//  own random id (/dns-query/p/<id>). The server uses that id to tell phones apart. "Allow verification"
//  asks the server to let ppq.apple.com through for this id only, for 10 minutes, so iOS can verify a
//  developer or enterprise certificate. Afterwards "Block again now" turns it off, and it also turns
//  itself off when the time is up.
//
//  2.13.26: the windows are short. A developer-certificate install opens one automatically for at most
//  2 minutes, the manual button allows at most 3 minutes, and the server closes either 45 seconds after
//  it answers this iPhone's first ppq.apple.com lookup.
//

import Foundation
import UIKit
import Security
import Darwin

enum ShieldPhone {
	static let idKey = "Assign.shieldPhoneID"
	static let installedKey = "Assign.shieldPhoneProfileInstalled"

	/// This phone's random 32-hex id, created the first time it's needed.
	static var id: String {
		if let s = UserDefaults.standard.string(forKey: idKey), s.count == 32 { return s }
		var bytes = [UInt8](repeating: 0, count: 16)
		_ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
		let s = bytes.map { String(format: "%02x", $0) }.joined()
		UserDefaults.standard.set(s, forKey: idKey)
		return s
	}

	static func root(_ base: String) -> String {
		let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
		return trimmed.isEmpty ? ShieldView.defaultBase : trimmed
	}

	/// Same identifiers as the shared profile, so installing this replaces it instead of adding a second profile.
	static func mobileconfig(base: String, holdUpdates: Bool) -> Data {
		let path = holdUpdates ? "/dns-query/updates/p/" : "/dns-query/p/"
		let url = root(base) + path + id
		let name = holdUpdates ? "Assign Shield + hold iOS updates" : "Assign Shield (block revokes)"
		let identifier = holdUpdates ? "com.geegeekoby.assign.shield.noupdates" : "com.geegeekoby.assign.shield"
		let uuid = holdUpdates ? "5E0B1F57-4C0A-4B7E-9D0B-6A3C1D2E7A11" : "5E0B1F57-4C0A-4B7E-9D0B-6A3C1D2E7A01"
		let contentUuid = holdUpdates ? "5E0B1F57-4C0A-4B7E-9D0B-6A3C1D2E7A12" : "5E0B1F57-4C0A-4B7E-9D0B-6A3C1D2E7A02"
		let description = "Encrypted DNS that stops your iPhone asking Apple whether signed apps have been revoked. This copy belongs to this iPhone, so Assign can allow developer verification for this iPhone only."
		let xml = """
		<?xml version="1.0" encoding="UTF-8"?>
		<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
		<plist version="1.0">
		<dict>
		\t<key>PayloadContent</key>
		\t<array>
		\t\t<dict>
		\t\t\t<key>DNSSettings</key>
		\t\t\t<dict>
		\t\t\t\t<key>DNSProtocol</key>
		\t\t\t\t<string>HTTPS</string>
		\t\t\t\t<key>ServerURL</key>
		\t\t\t\t<string>\(escape(url))</string>
		\t\t\t</dict>
		\t\t\t<key>PayloadDescription</key>
		\t\t\t<string>\(escape(description))</string>
		\t\t\t<key>PayloadDisplayName</key>
		\t\t\t<string>\(escape(name))</string>
		\t\t\t<key>PayloadIdentifier</key>
		\t\t\t<string>\(identifier).dns</string>
		\t\t\t<key>PayloadType</key>
		\t\t\t<string>com.apple.dnsSettings.managed</string>
		\t\t\t<key>PayloadUUID</key>
		\t\t\t<string>\(contentUuid)</string>
		\t\t\t<key>PayloadVersion</key>
		\t\t\t<integer>1</integer>
		\t\t</dict>
		\t</array>
		\t<key>PayloadDescription</key>
		\t<string>\(escape(description))</string>
		\t<key>PayloadDisplayName</key>
		\t<string>\(escape(name))</string>
		\t<key>PayloadIdentifier</key>
		\t<string>\(identifier)</string>
		\t<key>PayloadOrganization</key>
		\t<string>Assign</string>
		\t<key>PayloadRemovalDisallowed</key>
		\t<false/>
		\t<key>PayloadType</key>
		\t<string>Configuration</string>
		\t<key>PayloadUUID</key>
		\t<string>\(uuid)</string>
		\t<key>PayloadVersion</key>
		\t<integer>1</integer>
		</dict>
		</plist>
		"""
		return Data(xml.utf8)
	}

	@MainActor
	static func download(base: String, holdUpdates: Bool) {
		let fileName = holdUpdates ? "Assign-Shield-NoUpdates.mobileconfig" : "Assign-Shield.mobileconfig"
		do {
			try AssignProfileServer.shared.serve(mobileconfig(base: base, holdUpdates: holdUpdates), fileName: fileName) { url in
				DispatchQueue.main.async {
					UIApplication.shared.open(url, options: [:]) { ok in
						if !ok {
							UIAlertController.showAlertWithOk(title: .localized("Error"), message: .localized("Couldn't open Safari to download the Shield profile."))
						}
					}
				}
			}
			UserDefaults.standard.set(true, forKey: installedKey)
		} catch {
			UIAlertController.showAlertWithOk(title: .localized("Error"), message: .localized("Couldn't start the download for the Shield profile.") + "\n" + error.localizedDescription)
		}
	}

	struct State {
		var allowed: Bool
		var secondsLeft: Int
	}

	/// action is "allow", "block", "install" or "status". id defaults to the id this copy uses for its own profile.
	static func request(base: String, action: String, timeout: TimeInterval = 20, id phoneId: String? = nil) async throws -> State {
		guard let url = URL(string: root(base) + "/api/shield-phone") else { throw URLError(.badURL) }
		var req = URLRequest(url: url)
		req.httpMethod = "POST"
		req.timeoutInterval = timeout
		req.setValue("application/json", forHTTPHeaderField: "Content-Type")
		req.httpBody = try JSONSerialization.data(withJSONObject: ["id": phoneId ?? id, "action": action])
		let (data, resp) = try await URLSession.shared.data(for: req)
		let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
		let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
		guard code == 200, let obj else {
			let msg = (obj?["error"] as? String) ?? "HTTP \(code)"
			throw NSError(domain: "AssignShield", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
		}
		return State(allowed: obj["allowed"] as? Bool ?? false, secondsLeft: obj["secondsLeft"] as? Int ?? 0)
	}

	// MARK: Automatic window during a developer-certificate install (2.13.26)

	static let baseKey = "Assign.shieldBaseURL"

	/// True once this phone has downloaded "Shield for this iPhone". Only then can the server tell this phone apart.
	static var phoneProfileDownloaded: Bool { UserDefaults.standard.bool(forKey: installedKey) }

	static var savedBase: String {
		let s = UserDefaults.standard.string(forKey: baseKey) ?? ""
		return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ShieldView.defaultBase : s
	}

	/// Just before a developer-certificate install starts, ask the server to let ppq.apple.com through for this
	/// iPhone only, for at most 2 minutes. The server closes it 45 seconds after it answers this iPhone's first
	/// verification lookup. Does nothing if "Shield for this iPhone" was never downloaded, and never throws:
	/// a Shield problem must not stop or fail an install. Waits at most a few seconds for the server.
	static func allowForCertificateInstall() async {
		// 2.13.27: ask DNS which per-phone profile this iPhone is actually using. A developer-certificate Assign can be
		// a separate app (PPQ Protection changes its bundle ID), so it may never have downloaded the profile itself,
		// and its own id may not be the one in the installed profile.
		guard let phoneId = await activePhoneId(timeout: 3) else { return }
		await withTaskGroup(of: Void.self) { group in
			group.addTask {
				_ = try? await request(base: savedBase, action: "install", timeout: 6, id: phoneId)
			}
			group.addTask {
				try? await Task.sleep(nanoseconds: 6_000_000_000)
			}
			_ = await group.next()
			group.cancelAll()
		}
	}

	// MARK: Which per-phone profile this iPhone uses (2.13.27)

	static let discoveredKey = "Assign.shieldPhoneDiscoveredID"
	/// Looked up through the iPhone's DNS. Only the Shield server answers it, and only for a per-phone profile:
	/// the answer's IPv6 address is that profile's id. Through the shared Shield profile the name doesn't exist.
	static let discoveryName = "shield-phone-id.assign.invalid"

	/// The id found by the last successful lookup, if any.
	static var discoveredId: String? {
		guard let s = UserDefaults.standard.string(forKey: discoveredKey), s.count == 32 else { return nil }
		return s
	}

	/// The id of the per-phone profile this iPhone uses, or nil if it isn't using one.
	/// A fresh lookup wins. If the lookup can't finish in time, use the last id found, else this copy's own id
	/// if this copy downloaded the profile. If the lookup says no per-phone profile is in use, returns nil.
	static func activePhoneId(timeout: TimeInterval) async -> String? {
		switch await lookupInstalledId(timeout: timeout) {
		case .found(let found):
			UserDefaults.standard.set(found, forKey: discoveredKey)
			return found
		case .none:
			UserDefaults.standard.removeObject(forKey: discoveredKey)
			// No per-phone profile answered. If this copy downloaded one, still try its own id, as 2.13.26 did:
			// opening a window for an id the iPhone isn't using changes nothing on the iPhone.
			return phoneProfileDownloaded ? id : nil
		case .unknown:
			if let d = discoveredId { return d }
			return phoneProfileDownloaded ? id : nil
		}
	}

	enum Lookup { case found(String), none, unknown }

	/// Runs the blocking lookup in the background and gives up after timeout, without waiting for a stuck lookup.
	static func lookupInstalledId(timeout: TimeInterval) async -> Lookup {
		await withCheckedContinuation { (cont: CheckedContinuation<Lookup, Never>) in
			let once = LookupOnce(cont)
			DispatchQueue.global(qos: .userInitiated).async { once.finish(blockingLookup()) }
			DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { once.finish(.unknown) }
		}
	}

	/// Blocking AAAA lookup. An IPv6 answer that isn't :: is the id. No address, or NXDOMAIN, means no per-phone profile.
	/// Any other failure (offline, timeout) is unknown.
	static func blockingLookup() -> Lookup {
		var hints = addrinfo()
		hints.ai_family = AF_INET6
		hints.ai_socktype = SOCK_STREAM
		var res: UnsafeMutablePointer<addrinfo>?
		let rc = getaddrinfo(discoveryName, nil, &hints, &res)
		if rc != 0 {
			// EAI_NONAME / EAI_NODATA: the name doesn't exist or has no AAAA, so no per-phone profile answered.
			if rc == EAI_NONAME || rc == EAI_NODATA { return .none }
			return .unknown
		}
		defer { freeaddrinfo(res) }
		var p = res
		while let cur = p {
			if cur.pointee.ai_family == AF_INET6, let sa = cur.pointee.ai_addr {
				let bytes: [UInt8] = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sin6 in
					withUnsafeBytes(of: sin6.pointee.sin6_addr) { Array($0) }
				}
				if bytes.count == 16, bytes.contains(where: { $0 != 0 }) {
					return .found(bytes.map { String(format: "%02x", $0) }.joined())
				}
			}
			p = cur.pointee.ai_next
		}
		return .none
	}

	private static func escape(_ s: String) -> String {
		s.replacingOccurrences(of: "&", with: "&amp;")
			.replacingOccurrences(of: "<", with: "&lt;")
			.replacingOccurrences(of: ">", with: "&gt;")
	}
}

/// Resumes a lookup continuation once, from whichever of the lookup or the timeout finishes first.
private final class LookupOnce: @unchecked Sendable {
	private let lock = NSLock()
	private var cont: CheckedContinuation<ShieldPhone.Lookup, Never>?
	init(_ cont: CheckedContinuation<ShieldPhone.Lookup, Never>) { self.cont = cont }
	func finish(_ result: ShieldPhone.Lookup) {
		lock.lock()
		let c = cont
		cont = nil
		lock.unlock()
		c?.resume(returning: result)
	}
}
