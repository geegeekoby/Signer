//
//  NotificationsManager.swift
//  Assign (GPL-3.0-or-later)
//
//  Pairs Assign with Assign Web, registers Run in Assign apps for notifications,
//  and (via AssignHost) captures a Cloud app's session in-process. Never logs the session.
//

import Foundation
import UserNotifications

/// Server-side Cloud check for one signed app. No session or recipe is included.
struct CloudCheckStatus: Equatable {
	var state: String
	var detail: String
}

/// An app signed & installed by Assign, with the notification method chosen for it.
struct SignedNotifyApp: Codable, Identifiable, Equatable {
	var id: String { bundleId }
	var bundleId: String
	var name: String
	var method: String
}

@MainActor
final class NotificationsManager: ObservableObject {
	static let shared = NotificationsManager()

	static let defaultBase = "https://signer-web-uniqu3nam3-4589.vercel.app"

	private let d = UserDefaults.standard
	private let baseKey = "Assign.notify.base"
	private let tokenKey = "Assign.notify.token"
	private let topicKey = "Assign.notify.topic"

	@Published private(set) var isPaired: Bool = false
	@Published private(set) var topic: String = ""
	/// Sign & Install apps (not Run in Assign) that were registered with a notification method.
	@Published private(set) var signedApps: [SignedNotifyApp] = []
	/// Live Cloud check state from Assign Web, keyed by bundle ID. Empty until a refresh finishes.
	@Published private(set) var checks: [String: CloudCheckStatus] = [:]
	@Published private(set) var checksLoaded = false
	private let signedKey = "Assign.notify.signedApps"

	var base: String { d.string(forKey: baseKey) ?? Self.defaultBase }
	var token: String? { d.string(forKey: tokenKey) }
	var ntfyTopicURL: URL? { topic.isEmpty ? nil : URL(string: "ntfy://ntfy.sh/\(topic)") }
	var ntfyWebURL: URL? { topic.isEmpty ? nil : URL(string: "https://ntfy.sh/\(topic)") }

	private init() {
		isPaired = token != nil
		topic = d.string(forKey: topicKey) ?? ""
		if let data = d.data(forKey: signedKey), let list = try? JSONDecoder().decode([SignedNotifyApp].self, from: data) {
			signedApps = list
		}
	}

	private static let lastKey = "Assign.notify.lastChoice"

	/// The notification method last chosen for this app, if any.
	static func lastChoice(bundleId: String?) -> String? {
		guard let bundleId, let d = UserDefaults.standard.dictionary(forKey: lastKey) as? [String: String] else { return nil }
		return d[bundleId]
	}

	static func rememberChoice(bundleId: String?, method: String) {
		guard let bundleId else { return }
		var d = (UserDefaults.standard.dictionary(forKey: lastKey) as? [String: String]) ?? [:]
		d[bundleId] = method
		UserDefaults.standard.set(d, forKey: lastKey)
	}

	/// Default choice for the Notifications picker: the app's last choice if there is one, otherwise Cloud for
	/// Instagram when Assign is paired with Assign Web, otherwise Normal ("off").
	static func defaultMethod(bundleId: String?) -> String {
		if let last = lastChoice(bundleId: bundleId) { return last }
		let paired = NotificationsManager.shared.isPaired
		if paired, NotifyMethodExplainer.accountCheckSupported(bundleID: bundleId) { return "cloud" }
		return "off"
	}

	/// Called before signing: Cloud bundles the compiled notifier dylib with this app's Assign Web details.
	func prepareSign(method: String, bundleId: String?, name: String? = nil) {
		if method == "cloud", let token, let bundleId {
			var cfg = ["base": base, "token": token, "bundleId": bundleId]
			if let name, !name.isEmpty { cfg["name"] = name }
			d.set(cfg, forKey: "Assign.notify.pendingSign")
		} else {
			d.removeObject(forKey: "Assign.notify.pendingSign")
		}
	}

	/// Called after a successful Sign & Install: remembers the choice and registers the app with Assign Web.
	func recordSigned(bundleId: String?, name: String, method: String) {
		guard let bundleId else { return }
		NotificationsManager.rememberChoice(bundleId: bundleId, method: method)
		signedApps.removeAll { $0.bundleId == bundleId }
		if method != "off" { signedApps.append(SignedNotifyApp(bundleId: bundleId, name: name, method: method)) }
		_saveSigned()
		if method != "off" { Task { await register(id: bundleId, bundleId: bundleId, name: name, method: method) } }
	}

	func setSignedMethod(_ app: SignedNotifyApp, method: String) {
		guard let i = signedApps.firstIndex(where: { $0.bundleId == app.bundleId }) else { return }
		signedApps[i].method = method
		NotificationsManager.rememberChoice(bundleId: app.bundleId, method: method)
		_saveSigned()
		let a = signedApps[i]
		Task { await register(id: a.bundleId, bundleId: a.bundleId, name: a.name, method: method) }
	}

	private func _saveSigned() {
		if let data = try? JSONEncoder().encode(signedApps) { d.set(data, forKey: signedKey) }
	}

	func setBase(_ s: String) { if !s.isEmpty { d.set(s, forKey: baseKey) } }

	private struct PairResponse: Decodable { let token: String; let ntfyTopic: String? }

	func pair(code: String) async throws {
		guard let url = URL(string: base + "/api/notify?op=pair") else { throw URLError(.badURL) }
		var req = URLRequest(url: url)
		req.httpMethod = "POST"
		req.setValue("application/json", forHTTPHeaderField: "content-type")
		// Codes are shown as "ABCD EFGH"; send only the letters and digits.
		let clean = code.uppercased().filter { $0.isLetter || $0.isNumber }
		req.httpBody = try JSONSerialization.data(withJSONObject: ["code": clean])
		let data: Data, resp: URLResponse
		do { (data, resp) = try await URLSession.shared.data(for: req) }
		catch { throw NSError(domain: "Assign", code: 2, userInfo: [NSLocalizedDescriptionKey: String.localized("Couldn't reach Assign Web: ") + error.localizedDescription]) }
		guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
			let server = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String
			throw NSError(domain: "Assign", code: 1, userInfo: [NSLocalizedDescriptionKey: server ?? String.localized("Pairing failed. Show a new code in Assign Web and enter it within 10 minutes.")])
		}
		let pr = try JSONDecoder().decode(PairResponse.self, from: data)
		d.set(pr.token, forKey: tokenKey)
		if let t = pr.ntfyTopic, !t.isEmpty { d.set(t, forKey: topicKey); topic = t }
		isPaired = true
	}

	func unpair() {
		d.removeObject(forKey: tokenKey)
		d.removeObject(forKey: topicKey)
		isPaired = false
		topic = ""
	}

	/// Registers a Run in Assign app with Assign Web so it shows up in notification settings.
	func register(id: String, bundleId: String, name: String, method: String, click: String? = nil) async {
		guard let tok = token, let url = URL(string: base + "/api/notify?op=register") else { return }
		var req = URLRequest(url: url)
		req.httpMethod = "POST"
		req.setValue("application/json", forHTTPHeaderField: "content-type")
		req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
		var body: [String: Any] = ["bundleId": bundleId, "name": name, "method": method]
		if let click { body["click"] = click }
		req.httpBody = try? JSONSerialization.data(withJSONObject: body)
		_ = try? await URLSession.shared.data(for: req)
	}

	/// Asks Assign Web how each Cloud app is being checked. The reply has no session or recipe.
	func refreshChecks() async {
		guard let tok = token, let url = URL(string: base + "/api/notify?op=status") else { return }
		var req = URLRequest(url: url)
		req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
		do {
			let (data, resp) = try await URLSession.shared.data(for: req)
			guard (resp as? HTTPURLResponse)?.statusCode == 200,
				  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
				  let apps = obj["apps"] as? [[String: Any]] else { return }
			var next: [String: CloudCheckStatus] = [:]
			for row in apps {
				guard let id = row["bundleId"] as? String, let state = row["checkState"] as? String else { continue }
				next[id] = CloudCheckStatus(state: state, detail: (row["detail"] as? String) ?? "")
			}
			checks = next
			checksLoaded = true
		} catch {}
	}

	/// Asks Assign Web to push a test notification to the paired ntfy topic. Returns a message to show.
	func sendServerTest() async -> String {
		guard let tok = token else { return String.localized("Not connected to Assign Web.") }
		guard let url = URL(string: base + "/api/notify?op=test") else { return "Bad server address." }
		var req = URLRequest(url: url)
		req.httpMethod = "POST"
		req.setValue("application/json", forHTTPHeaderField: "content-type")
		req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
		req.httpBody = Data("{}".utf8)
		do {
			let (data, resp) = try await URLSession.shared.data(for: req)
			let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
			let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
			if code == 200, (obj?["ok"] as? Bool) == true { return String.localized("Sent. Check ntfy on your iPhone.") }
			if let e = obj?["error"] as? String { return e }
			return String.localized("ntfy did not accept it (HTTP \(code)). Try again.")
		} catch {
			return String.localized("Couldn't reach Assign Web: ") + error.localizedDescription
		}
	}

	/// URL of the Assign Web page that offers "Add to Home Screen" for a Run in Assign app.
	func homeScreenURL(id: String, name: String) -> URL? {
		var c = URLComponents(string: base + "/clip.html")
		c?.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "name", value: name)]
		return c?.url
	}

	func requestAuthorization() {
		UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
	}

	/// Minimal Local path: show a local notification branded with the guest app's name.
	func showLocal(appName: String, body: String) {
		requestAuthorization()
		let c = UNMutableNotificationContent()
		c.title = appName
		c.body = body
		c.sound = .default
		let req = UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)
		UNUserNotificationCenter.current().add(req)
	}
}
