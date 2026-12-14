//
//  SignChoiceStore.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//

import Foundation

/// An extension (or watch app / App Clip) bundled inside an app.
struct AppExtensionItem: Identifiable, Hashable {
	/// Path relative to the .app bundle, e.g. "PlugIns/Share.appex".
	let relativePath: String
	let name: String
	let bundleIdentifier: String?
	var id: String { relativePath }
}

enum AppExtensionScanner {
	static let folders: [(folder: String, ext: String)] = [
		("PlugIns", "appex"), ("Extensions", "appex"), ("Watch", "app"), ("AppClips", "app")
	]

	static func extensions(in app: AppInfoPresentable) -> [AppExtensionItem] {
		guard let dir = Storage.shared.getAppDirectory(for: app) else { return [] }
		var items: [AppExtensionItem] = []
		for (folder, ext) in folders {
			let folderURL = dir.appendingPathComponent(folder)
			guard let names = try? FileManager.default.contentsOfDirectory(atPath: folderURL.path) else { continue }
			for n in names.sorted() where (n as NSString).pathExtension == ext {
				let bundle = folderURL.appendingPathComponent(n)
				let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any]
				let display = (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String)
				let fallback = (n as NSString).deletingPathExtension
				let name = (display?.isEmpty == false) ? display! : fallback
				items.append(AppExtensionItem(relativePath: "\(folder)/\(n)", name: name, bundleIdentifier: info?["CFBundleIdentifier"] as? String))
			}
		}
		return items
	}
}

/// The Sign screen's Local / Cloud / Normal choice, remembered per app.
enum SignChoiceStore {
	private static let choiceKey = "Assign.sign.cardChoice"
	private static let extOffKey = "Assign.sign.extensionsOff"

	static func lastChoice(bundleId: String?) -> String? {
		guard let bundleId, let d = UserDefaults.standard.dictionary(forKey: choiceKey) as? [String: String] else { return nil }
		return d[bundleId]
	}

	static func remember(bundleId: String?, choice: String) {
		guard let bundleId else { return }
		var d = (UserDefaults.standard.dictionary(forKey: choiceKey) as? [String: String]) ?? [:]
		d[bundleId] = choice
		UserDefaults.standard.set(d, forKey: choiceKey)
	}

	/// Relative paths of extensions the user switched off for Normal, if ever saved.
	static func extensionsOff(bundleId: String?) -> Set<String>? {
		guard let bundleId, let d = UserDefaults.standard.dictionary(forKey: extOffKey) as? [String: [String]], let a = d[bundleId] else { return nil }
		return Set(a)
	}

	static func rememberExtensionsOff(bundleId: String?, off: Set<String>) {
		guard let bundleId else { return }
		var d = (UserDefaults.standard.dictionary(forKey: extOffKey) as? [String: [String]]) ?? [:]
		d[bundleId] = Array(off).sorted()
		UserDefaults.standard.set(d, forKey: extOffKey)
	}
}

/// What the Sign screen decided about extensions, applied by the Apple ID signing paths.
/// Keyed by the app's original bundle ID so other signing paths are unaffected.
final class NormalSignPlan {
	static let shared = NormalSignPlan()
	private let lock = NSLock()
	private var plans: [String: [AppExtensionItem]] = [:]
	/// Profiles fetched for kept extensions, keyed by the extension's bundle ID as it will be after signing.
	var extensionProfiles: [String: Data] = [:]

	/// Normal chosen: keep these extensions (may be empty), remove every other one.
	func setNormal(bundleId: String?, kept: [AppExtensionItem]) {
		guard let bundleId else { return }
		lock.lock(); plans[bundleId] = kept; lock.unlock()
	}

	func clear(bundleId: String?) {
		guard let bundleId else { return }
		lock.lock(); plans[bundleId] = nil; lock.unlock()
	}

	func normalKept(bundleId: String?) -> [AppExtensionItem]? {
		guard let bundleId else { return nil }
		lock.lock(); defer { lock.unlock() }
		return plans[bundleId]
	}
}

