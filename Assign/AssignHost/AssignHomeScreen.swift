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
import SafariServices

enum AssignHomeScreen {
	/// URL a Home Screen icon (or a Shortcuts "Open URL" action) uses to start this app.
	static func launchURL(for app: AssignHostedApp) -> URL {
		var c = URLComponents()
		c.scheme = "assign"
		c.host = "run"
		c.queryItems = [URLQueryItem(name: "id", value: app.id)]
		return c.url ?? URL(string: "assign://run?id=\(app.id)")!
	}

	/// Builds the Web Clip profile and opens it, so iOS offers to download it.
	/// The user then installs it from Settings > Profile Downloaded.
	@MainActor
	static func add(_ app: AssignHostedApp) {
		guard let data = profile(for: app) else {
			UIAlertController.showAlertWithOk(title: .localized("Error"), message: .localized("Couldn't create the Home Screen icon."))
			return
		}
		guard let url = URL(string: "data:application/x-apple-aspen-config;base64," + data.base64EncodedString()) else { return }
		let safari = SFSafariViewController(url: url)
		safari.modalPresentationStyle = .pageSheet
		UIApplication.topViewController()?.present(safari, animated: true)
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
