//
//  DeviceUDID.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Works out this device's UDID for device registration.
//  Order: device.json written by the computer installer > pairing file (already used for IDevice installs;
//  the installer stamps its UDID key) > UDID learned from on-device pairing > AssignUDID stamped in Info.plist >
//  the only device in Assign's own signing profile > manual entry (only when the
//  installer didn't provide one) > MobileGestalt (jailbroken/entitled builds only).
//

import Foundation
import UIKit
import Network

enum DeviceUDID {
	static let manualKey = "Assign.appleID.manualUDID"

	static var manual: String? {
		get {
			let v = UserDefaults.standard.string(forKey: manualKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			return v.isEmpty ? nil : v
		}
		set { UserDefaults.standard.set(newValue, forKey: manualKey) }
	}

	/// UDID the computer installer saved in Documents/device.json.
	static func fromInstallerFile() -> String? {
		let url = URL.documentsDirectory.appendingPathComponent("device.json")
		guard
			let data = try? Data(contentsOf: url),
			let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			let u = dict["udid"] as? String
		else { return nil }
		let t = u.trimmingCharacters(in: .whitespacesAndNewlines)
		return isPlausible(t) ? t.uppercased() : nil
	}

	/// Device name the installer saved, if any.
	static var installerDeviceName: String? {
		let url = URL.documentsDirectory.appendingPathComponent("device.json")
		guard
			let data = try? Data(contentsOf: url),
			let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			let n = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
			!n.isEmpty
		else { return nil }
		return n
	}

	/// The UDID the computer installer left on this iPhone (device.json, or the UDID key in the pairing file).
	static func fromInstaller() -> (udid: String, source: String)? {
		if let d = fromInstallerFile() { return (d, "Saved by the installer") }
		if let p = fromPairingFile() {
			let t = p.trimmingCharacters(in: .whitespacesAndNewlines)
			if isPlausible(t) { return (t.uppercased(), "Pairing file") }
		}
		return nil
	}

	/// True when the installer provided this device's UDID, so sign-in and registration never ask for it.
	static var hasInstallerUDID: Bool { fromInstaller() != nil }

	static func fromPairingFile() -> String? {
		let url = URL.documentsDirectory.appendingPathComponent("pairingFile.plist")
		guard
			let data = try? Data(contentsOf: url),
			let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
		else { return nil }
		return (dict["UDID"] as? String) ?? (dict["UniqueDeviceID"] as? String)
	}

	static func fromMobileGestalt() -> String? {
		guard let handle = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_LAZY) else { return nil }
		defer { dlclose(handle) }
		guard let sym = dlsym(handle, "MGCopyAnswer") else { return nil }
		typealias MGCopyAnswer = @convention(c) (CFString) -> Unmanaged<CFTypeRef>?
		let fn = unsafeBitCast(sym, to: MGCopyAnswer.self)
		return fn("UniqueDeviceID" as CFString)?.takeRetainedValue() as? String
	}

	/// UDID stamped into Assign's Info.plist by the signer (AssignUDID), if any.
	static func fromInfoPlist() -> String? {
		guard let s = Bundle.main.object(forInfoDictionaryKey: "AssignUDID") as? String else { return nil }
		let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
		guard isPlausible(t) else { return nil }
		return t.uppercased()
	}

	/// Devices listed in this copy of Assign's own embedded provisioning profile. A free Apple ID or
	/// single-device profile lists only this iPhone; ad-hoc profiles can list several.
	static func fromOwnProfile() -> [String] {
		guard
			let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
			let data = try? Data(contentsOf: url),
			let start = data.range(of: Data("<?xml".utf8)),
			let end = data.range(of: Data("</plist>".utf8), options: .backwards),
			start.lowerBound < end.upperBound,
			let dict = try? PropertyListSerialization.propertyList(from: Data(data[start.lowerBound..<end.upperBound]), options: [], format: nil) as? [String: Any],
			let devices = dict["ProvisionedDevices"] as? [String]
		else { return [] }
		var seen = Set<String>()
		var out: [String] = []
		for d in devices {
			let t = d.trimmingCharacters(in: .whitespacesAndNewlines)
			guard isPlausible(t) else { continue }
			let u = t.uppercased()
			if seen.insert(u).inserted { out.append(u) }
		}
		return out
	}

	/// UDIDs to offer as tappable choices when the signing profile lists more than one device.
	static func profileCandidates() -> [String] {
		let all = fromOwnProfile()
		return all.count > 1 ? all : []
	}

	static func resolve() -> (udid: String, source: String)? {
		if let i = fromInstaller() { return i }
		if let s = UserDefaults.standard.string(forKey: "Assign.direct.pairedUDID"), !s.isEmpty { return (s, "Paired on this iPhone") }
		if let p = fromInfoPlist() { return (p, "Assign's Info.plist") }
		let own = fromOwnProfile()
		if own.count == 1 { return (own[0], "Assign's signing profile") }
		if let m = manual {
			let t = m.trimmingCharacters(in: .whitespacesAndNewlines)
			return (isPlausible(t) ? t.uppercased() : m, "Entered manually")
		}
		if let g = fromMobileGestalt() { return (g, "MobileGestalt") }
		return nil
	}

	/// Strict check for a UDID typed in by hand: 00008120-000C08382EB8201E (8 hex, dash, 16 hex) or the older 40 hex digits.
	/// Returns the upper-cased UDID, or nil when it doesn't match.
	static func normalised(_ s: String) -> String? {
		let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
		let pattern = "^([0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40})$"
		guard t.range(of: pattern, options: .regularExpression) != nil else { return nil }
		return t.uppercased()
	}

	static func isPlausible(_ s: String) -> Bool {
		let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
		let hex = CharacterSet(charactersIn: "0123456789abcdefABCDEF-")
		return (t.count == 25 || t.count == 40) && t.unicodeScalars.allSatisfy { hex.contains($0) }
	}
}

// MARK: - One-tap "Get UDID"

extension Notification.Name {
	/// Posted on the main queue after a UDID arrived through assign://udid?value=<UDID>.
	static let assignUDIDReceived = Notification.Name("Assign.udidReceived")
}

extension DeviceUDID {
	/// Assign Web's device-ID profile for the app: iOS posts this iPhone's attributes over HTTPS and the reply
	/// redirects to assign://udid?value=<UDID>. Needs the web/api/udid.ts "app=1" change to be deployed.
	static let webProfileURL = URL(string: "https://signer-web-uniqu3nam3-4589.vercel.app/api/udid?app=1")!

	/// Saves a UDID that came back from the profile flow. Returns the saved UDID, or nil if it isn't valid.
	@discardableResult
	static func saveReturned(_ raw: String?) -> String? {
		guard let raw, let u = normalised(raw) else { return nil }
		manual = u
		DispatchQueue.main.async {
			NotificationCenter.default.post(name: .assignUDIDReceived, object: nil, userInfo: ["udid": u])
		}
		return u
	}

	/// Handles assign://udid?value=<UDID> (or ?udid=<UDID>). Returns true when the URL is a UDID link.
	static func handleReturnURL(_ url: URL) -> Bool {
		guard url.scheme?.lowercased() == "assign", url.host?.lowercased() == "udid" else { return false }
		let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
		let raw = items.first(where: { $0.name.lowercased() == "value" })?.value
			?? items.first(where: { $0.name.lowercased() == "udid" })?.value
			?? url.pathComponents.first(where: { $0 != "/" })
		if saveReturned(raw) != nil { DispatchQueue.main.async { AssignHaptics.success() } }
		return true
	}

	/// Starts the Get UDID flow. Uses Assign Web when it serves the app profile (HTTPS, works even if iOS
	/// suspends Assign while the user is in Settings); otherwise falls back to a profile served by Assign on 127.0.0.1.
	static func startGetUDID() {
		var request = URLRequest(url: webProfileURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
		request.httpMethod = "GET"
		URLSession.shared.dataTask(with: request) { data, response, _ in
			let http = response as? HTTPURLResponse
			let type = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
			let webReady = http?.statusCode == 200 && (type.contains("aspen-config") || (data.map { String(decoding: $0.prefix(4096), as: UTF8.self).contains("Profile Service") } ?? false))
			DispatchQueue.main.async {
				if webReady {
					UIApplication.shared.open(webProfileURL)
				} else {
					AssignUDIDProfileServer.shared.start()
				}
			}
		}.resume()
	}
}

/// Fallback when Assign Web doesn't offer the app profile yet: serves a Profile Service .mobileconfig on
/// 127.0.0.1 whose callback is also on 127.0.0.1. iOS posts the device attributes there; Assign reads the UDID,
/// saves it, and redirects to assign://udid?value=<UDID> so the user lands back in Assign.
final class AssignUDIDProfileServer {
	static let shared = AssignUDIDProfileServer()
	private let queue = DispatchQueue(label: "com.geegeekoby.assign.udidserver")
	private var listener: NWListener?
	private var profile = Data()

	func start() {
		queue.sync { stopLocked() }
		let params = NWParameters.tcp
		params.requiredInterfaceType = .loopback
		params.allowLocalEndpointReuse = true
		guard let listener = try? NWListener(using: params, on: .any) else {
			Self.showError()
			return
		}
		queue.sync { self.listener = listener }
		var announced = false
		listener.stateUpdateHandler = { [weak self] state in
			guard let self else { return }
			switch state {
			case .ready:
				guard !announced, let port = listener.port else { return }
				announced = true
				self.profile = Self.mobileconfig(port: port.rawValue)
				DispatchQueue.main.async {
					#if !targetEnvironment(macCatalyst)
					BackgroundAudioManager.shared.start()
					#endif
					if let url = URL(string: "http://127.0.0.1:\(port.rawValue)/assign-udid.mobileconfig") {
						UIApplication.shared.open(url)
					}
				}
			case .failed:
				if !announced {
					announced = true
					DispatchQueue.main.async { Self.showError() }
				}
			default:
				break
			}
		}
		listener.newConnectionHandler = { [weak self] conn in self?.receive(conn, buffer: Data()) }
		listener.start(queue: queue)
		queue.asyncAfter(deadline: .now() + 600) { [weak self] in
			guard let self, self.listener === listener else { return }
			self.stopLocked()
			DispatchQueue.main.async { self.stopAudio() }
		}
	}

	private func stopAudio() {
		#if !targetEnvironment(macCatalyst)
		BackgroundAudioManager.shared.stop()
		#endif
	}

	private func stopLocked() {
		listener?.cancel()
		listener = nil
	}

	private static func showError() {
		UIAlertController.showAlertWithOk(
			title: .localized("Error"),
			message: .localized("Couldn't start the UDID profile download. Copy your UDID from Finder/iTunes, 3uTools or udid.tech and paste it instead.")
		)
	}

	static func mobileconfig(port: UInt16) -> Data {
		let xml = """
		<?xml version="1.0" encoding="UTF-8"?>
		<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
		<plist version="1.0">
		<dict>
			<key>PayloadContent</key>
			<dict>
				<key>URL</key>
				<string>http://127.0.0.1:\(port)/udid-callback</string>
				<key>DeviceAttributes</key>
				<array>
					<string>UDID</string>
					<string>PRODUCT</string>
					<string>VERSION</string>
				</array>
			</dict>
			<key>PayloadOrganization</key>
			<string>Assign</string>
			<key>PayloadDisplayName</key>
			<string>Assign – read device ID</string>
			<key>PayloadDescription</key>
			<string>Lets Assign read this iPhone's UDID. Nothing is installed; remove it afterwards if it stays listed.</string>
			<key>PayloadVersion</key>
			<integer>1</integer>
			<key>PayloadUUID</key>
			<string>\(UUID().uuidString.uppercased())</string>
			<key>PayloadIdentifier</key>
			<string>com.geegeekoby.assign.udid</string>
			<key>PayloadType</key>
			<string>Profile Service</string>
		</dict>
		</plist>
		"""
		return Data(xml.utf8)
	}

	/// Reads the whole request (headers plus Content-Length body), across as many packets as it takes.
	private func receive(_ conn: NWConnection, buffer: Data) {
		conn.start(queue: queue)
		read(conn, buffer: buffer)
	}

	private func read(_ conn: NWConnection, buffer: Data) {
		conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
			guard let self else { conn.cancel(); return }
			var buf = buffer
			if let data { buf.append(data) }
			if buf.count > 1_000_000 { conn.cancel(); return }
			if Self.isComplete(buf) {
				self.respond(conn, request: buf)
			} else if isComplete || error != nil {
				self.respond(conn, request: buf)
			} else {
				self.read(conn, buffer: buf)
			}
		}
	}

	private static let headerEnd = Data("\r\n\r\n".utf8)

	private static func split(_ request: Data) -> (head: String, body: Data)? {
		guard let r = request.range(of: headerEnd) else { return nil }
		return (String(decoding: request[request.startIndex..<r.lowerBound], as: UTF8.self), Data(request[r.upperBound...]))
	}

	private static func contentLength(_ head: String) -> Int? {
		for line in head.components(separatedBy: "\r\n") {
			let parts = line.split(separator: ":", maxSplits: 1)
			if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
				return Int(parts[1].trimmingCharacters(in: .whitespaces))
			}
		}
		return nil
	}

	/// Complete once the headers are in and, when Content-Length is given, the whole body has arrived.
	/// Without Content-Length a POST is only complete when the connection closes (checked by the caller).
	private static func isComplete(_ request: Data) -> Bool {
		guard let (head, body) = split(request) else { return false }
		if let length = contentLength(head) { return body.count >= length }
		return !head.hasPrefix("POST ")
	}

	/// Pulls the UDID out of what iOS posts (a CMS/PKCS#7 envelope around an XML plist, or the bare plist).
	static func udid(fromPosted body: Data) -> String? {
		guard
			let start = body.range(of: Data("<plist".utf8)) ?? body.range(of: Data("<?xml".utf8)),
			let end = body.range(of: Data("</plist>".utf8), options: .backwards),
			start.lowerBound < end.upperBound,
			let dict = try? PropertyListSerialization.propertyList(from: Data(body[start.lowerBound..<end.upperBound]), options: [], format: nil) as? [String: Any],
			let raw = dict["UDID"] as? String
		else { return nil }
		return DeviceUDID.normalised(raw)
	}

	private func respond(_ conn: NWConnection, request: Data) {
		let parts = Self.split(request)
		let firstLine = parts?.head.components(separatedBy: "\r\n").first ?? ""
		var response: Data
		var stopAfter = false
		if firstLine.hasPrefix("POST ") {
			if let udid = Self.udid(fromPosted: parts?.body ?? Data()) {
				DeviceUDID.manual = udid
				DispatchQueue.main.async {
					NotificationCenter.default.post(name: .assignUDIDReceived, object: nil, userInfo: ["udid": udid])
				}
				var head = "HTTP/1.1 301 Moved Permanently\r\n"
				head += "Location: assign://udid?value=\(udid)\r\n"
				head += "Content-Length: 0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
				response = Data(head.utf8)
				stopAfter = true
			} else {
				response = Data("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
			}
		} else if firstLine.hasPrefix("GET ") || firstLine.hasPrefix("HEAD ") {
			let body = firstLine.hasPrefix("HEAD ") ? Data() : profile
			var head = "HTTP/1.1 200 OK\r\n"
			head += "Content-Type: application/x-apple-aspen-config\r\n"
			head += "Content-Disposition: attachment; filename=\"assign-udid.mobileconfig\"\r\n"
			head += "Content-Length: \(profile.count)\r\n"
			head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
			response = Data(head.utf8) + body
		} else {
			response = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
		}
		conn.send(content: response, completion: .contentProcessed { [weak self] _ in
			conn.cancel()
			guard stopAfter, let self else { return }
			// Give Settings a moment to follow the redirect before shutting down.
			self.queue.asyncAfter(deadline: .now() + 5) {
				self.stopLocked()
				DispatchQueue.main.async { self.stopAudio() }
			}
		})
	}
}
