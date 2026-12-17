//
//  AssignHomeScreen.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Home Screen icons for apps that run inside Assign. Each icon is a full-screen Web Clip whose
//  URL is assign://run?id=<id>, installed from an on-device configuration profile, so tapping it
//  opens Assign straight into that app (same approach LiveContainer uses for its shortcuts).
//

import UIKit
import Network

enum AssignHomeScreen {
	/// URL a Home Screen icon (or a Shortcuts "Open URL" action) uses to start this app.
	static func launchURL(for app: AssignHostedApp) -> URL {
		var c = URLComponents()
		c.scheme = "assign"
		c.host = "run"
		c.queryItems = [URLQueryItem(name: "id", value: app.id)]
		return c.url ?? URL(string: "assign://run?id=\(app.id)")!
	}

	/// Builds the Web Clip profile and hands it to Safari from a tiny loopback HTTP server, so iOS
	/// offers to download it. The user then installs it from Settings > Profile Downloaded.
	/// (A data: URL can't be used here: SFSafariViewController only accepts http/https and throws,
	/// which closed Assign in 2.13.21.)
	@MainActor
	static func add(_ app: AssignHostedApp) {
		guard let data = profile(for: app) else {
			UIAlertController.showAlertWithOk(title: .localized("Error"), message: .localized("Couldn't create the Home Screen icon."))
			return
		}
		let safeName = app.name.components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
		let fileName = (safeName.isEmpty ? "AssignApp" : safeName) + ".mobileconfig"
		do {
			try AssignProfileServer.shared.serve(data, fileName: fileName) { url in
				DispatchQueue.main.async {
					UIApplication.shared.open(url, options: [:]) { ok in
						if !ok {
							UIAlertController.showAlertWithOk(title: .localized("Error"), message: .localized("Couldn't open Safari to download the Home Screen icon."))
						}
					}
				}
			}
		} catch {
			UIAlertController.showAlertWithOk(title: .localized("Error"), message: .localized("Couldn't start the download for the Home Screen icon.") + "\\n" + error.localizedDescription)
		}
	}

	static func copyLaunchLink(_ app: AssignHostedApp) {
		UIPasteboard.general.string = launchURL(for: app).absoluteString
	}

	static func profile(for app: AssignHostedApp) -> Data? {
		guard let icon = iconPNG(for: app) else { return nil }
		let label = app.name.isEmpty ? app.bundleIdentifier : app.name
		let base = "com.geegeekoby.assign.webclip.\(app.id)"
		let clip: [String: Any] = [
			"FullScreen": true,
			"Icon": icon,
			"IgnoreManifestScope": true,
			"IsRemovable": true,
			"Label": label,
			"Precomposed": true,
			"URL": launchURL(for: app).absoluteString,
			"PayloadDescription": "Opens \(label) in Assign",
			"PayloadDisplayName": label,
			"PayloadIdentifier": base + ".clip",
			"PayloadType": "com.apple.webClip.managed",
			"PayloadUUID": UUID().uuidString,
			"PayloadVersion": 1,
		]
		let root: [String: Any] = [
			"PayloadContent": [clip],
			"PayloadDescription": "Adds a Home Screen icon that opens \(label) inside Assign.",
			"PayloadDisplayName": "\(label) (Assign)",
			"PayloadIdentifier": base,
			"PayloadOrganization": "Assign",
			"PayloadRemovalDisallowed": false,
			"PayloadType": "Configuration",
			"PayloadUUID": UUID().uuidString,
			"PayloadVersion": 1,
		]
		return try? PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
	}

	// MARK: Icon

	static func icon(for app: AssignHostedApp) -> UIImage? {
		let bundleURL = URL.documentsDirectory.appendingPathComponent(app.bundlePath)
		let bundle = Bundle(url: bundleURL)
		let info = bundle?.infoDictionary ?? (NSDictionary(contentsOf: bundleURL.appendingPathComponent("Info.plist")) as? [String: Any]) ?? [:]
		var names: [String] = []
		for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
			if let icons = info[key] as? [String: Any], let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
				if let files = primary["CFBundleIconFiles"] as? [String] { names += files.reversed() }
				if let name = primary["CFBundleIconName"] as? String { names.append(name) }
			}
		}
		if let files = info["CFBundleIconFiles"] as? [String] { names += files.reversed() }
		if let file = info["CFBundleIconFile"] as? String { names.append(file) }
		names += ["AppIcon60x60", "AppIcon76x76", "AppIcon", "Icon"]

		var best: UIImage?
		func consider(_ image: UIImage?) {
			guard let image else { return }
			if (best?.size.width ?? 0) * (best?.scale ?? 1) < image.size.width * image.scale { best = image }
		}
		let files = (try? FileManager.default.contentsOfDirectory(atPath: bundleURL.path)) ?? []
		for name in names {
			if let bundle { consider(UIImage(named: name, in: bundle, compatibleWith: nil)) }
			let stem = (name as NSString).deletingPathExtension
			for file in files where file.hasPrefix(stem) && file.lowercased().hasSuffix(".png") {
				consider(UIImage(contentsOfFile: bundleURL.appendingPathComponent(file).path))
			}
			if best != nil, (best!.size.width * best!.scale) >= 120 { break }
		}
		return best
	}

	/// 180x180 opaque PNG; falls back to the app's first letter when its icon can't be read.
	static func iconPNG(for app: AssignHostedApp) -> Data? {
		let side: CGFloat = 180
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		format.opaque = true
		let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
		let source = icon(for: app)
		let image = renderer.image { ctx in
			let rect = CGRect(x: 0, y: 0, width: side, height: side)
			if let source {
				UIColor.white.setFill()
				ctx.fill(rect)
				source.draw(in: rect)
			} else {
				UIColor(red: 0.08, green: 0.72, blue: 0.65, alpha: 1).setFill()
				ctx.fill(rect)
				let letter = String((app.name.first ?? "A")).uppercased() as NSString
				let attrs: [NSAttributedString.Key: Any] = [
					.font: UIFont.systemFont(ofSize: 96, weight: .bold),
					.foregroundColor: UIColor.white,
				]
				let size = letter.size(withAttributes: attrs)
				letter.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: attrs)
			}
		}
		return image.pngData()
	}

	// MARK: Hand-off from a running app

	/// While an app runs inside Assign, an assign:// link (e.g. another Home Screen icon) is caught by
	/// AssignHost, saved here, and Assign restarts so its own UI can handle it.
	static var pendingURLFile: URL {
		URL.documentsDirectory.appendingPathComponent("Assign Apps", isDirectory: true).appendingPathComponent(".pendingURL")
	}

	static func takePendingURL() -> URL? {
		let file = pendingURLFile
		guard let s = try? String(contentsOf: file, encoding: .utf8) else { return nil }
		try? FileManager.default.removeItem(at: file)
		return URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines))
	}
}

// MARK: - Loopback server for the profile download

/// Serves one .mobileconfig on 127.0.0.1 so Safari can download it as a configuration profile.
final class AssignProfileServer {
	static let shared = AssignProfileServer()
	private let queue = DispatchQueue(label: "com.geegeekoby.assign.profileserver")
	private var listener: NWListener?
	private var payload = Data()
	private var fileName = "AssignApp.mobileconfig"
	private var bgTask: UIBackgroundTaskIdentifier = .invalid

	/// Starts (or restarts) the server and calls the ready callback with the download URL once it's listening.
	func serve(_ data: Data, fileName: String, ready: @escaping (URL) -> Void) throws {
		queue.sync { stopLocked() }
		let params = NWParameters.tcp
		params.requiredInterfaceType = .loopback
		params.allowLocalEndpointReuse = true
		let listener = try NWListener(using: params, on: .any)
		queue.sync {
			self.payload = data
			self.fileName = fileName
			self.listener = listener
		}
		var announced = false
		listener.stateUpdateHandler = { [weak self] state in
			guard let self else { return }
			switch state {
			case .ready:
				guard !announced, let port = listener.port else { return }
				announced = true
				if let url = URL(string: "http://127.0.0.1:\(port.rawValue)/\(fileName)") { ready(url) }
			case .failed, .cancelled:
				if !announced {
					announced = true
					DispatchQueue.main.async {
						UIAlertController.showAlertWithOk(title: .localized("Error"), message: .localized("Couldn't start the download for the Home Screen icon."))
					}
				}
			default:
				break
			}
		}
		listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
		listener.start(queue: queue)
		// Safari fetches the profile after Assign goes to the background; stay alive long enough.
		DispatchQueue.main.async {
			self.endBackground()
			self.bgTask = UIApplication.shared.beginBackgroundTask(withName: "Assign profile download") { [weak self] in self?.endBackground() }
		}
		queue.asyncAfter(deadline: .now() + 120) { [weak self] in
			guard let self, self.listener === listener else { return }
			self.stopLocked()
			DispatchQueue.main.async { self.endBackground() }
		}
	}

	private func stopLocked() {
		listener?.cancel()
		listener = nil
	}

	@MainActor
	private func endBackground() {
		if bgTask != .invalid {
			UIApplication.shared.endBackgroundTask(bgTask)
			bgTask = .invalid
		}
	}

	private func handle(_ conn: NWConnection) {
		conn.start(queue: queue)
		conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
			guard let self else { conn.cancel(); return }
			let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
			let firstLine = request.components(separatedBy: "\r\n").first ?? ""
			var response: Data
			if firstLine.hasPrefix("GET ") || firstLine.hasPrefix("HEAD ") {
				let body = firstLine.hasPrefix("HEAD ") ? Data() : self.payload
				var head = "HTTP/1.1 200 OK\r\n"
				head += "Content-Type: application/x-apple-aspen-config\r\n"
				head += "Content-Disposition: attachment; filename=\"\(self.fileName)\"\r\n"
				head += "Content-Length: \(self.payload.count)\r\n"
				head += "Cache-Control: no-store\r\n"
				head += "Connection: close\r\n\r\n"
				response = Data(head.utf8) + body
			} else {
				response = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
			}
			conn.send(content: response, completion: .contentProcessed { _ in conn.cancel() })
		}
	}
}
