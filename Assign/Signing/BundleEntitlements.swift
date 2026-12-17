//
//  BundleEntitlements.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Reads the entitlements already signed into an app, before zsign replaces them.
//

import Foundation

enum BundleEntitlements {
	static func read(executable: URL) -> [String: Any] {
		guard let data = LCGetMachOEntitlements(executable.path),
			  let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
		else { return [:] }
		return dict
	}

	static func readApp(_ appDir: URL) -> [String: Any] {
		guard let exec = Bundle(url: appDir)?.executableURL else { return [:] }
		return read(executable: exec)
	}

	/// Main binary plus any extensions that will be kept, keyed by each binary's original bundle ID.
	static func companions(app: AppInfoPresentable, kept: [AppExtensionItem]?) -> [String: [String: Any]] {
		guard let dir = Storage.shared.getAppDirectory(for: app) else { return [:] }
		var out: [String: [String: Any]] = [:]
		let mainID = (NSDictionary(contentsOf: dir.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String) ?? app.identifier
		if let mainID, !mainID.isEmpty {
			out[mainID] = readApp(dir)
		}
		for item in kept ?? [] {
			guard let id = item.bundleIdentifier, !id.isEmpty else { continue }
			let bundle = dir.appendingPathComponent(item.relativePath)
			guard let exec = Bundle(url: bundle)?.executableURL else { continue }
			out[id] = read(executable: exec)
		}
		return out
	}
}
