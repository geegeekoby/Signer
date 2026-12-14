//
//  AssignNotifier.swift — Assign (GPL-3.0-or-later)
//  Stages the bundled notifier dylib and writes its per-app config during Cloud Sign & Install.
//
import Foundation

enum AssignNotifier {
	/// Decodes the CI-built notifier dylib (bundled as a base64 resource) to a temp file.
	static func stagedDylib() -> URL? {
		guard
			let u = Bundle.main.url(forResource: "AssignNotify.dylib", withExtension: "b64"),
			let text = try? String(contentsOf: u, encoding: .utf8),
			let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines))
		else { return nil }
		let dest = FileManager.default.temporaryDirectory.appendingPathComponent("AssignNotify.dylib")
		try? FileManager.default.removeItem(at: dest)
		do { try data.write(to: dest) } catch { return nil }
		return dest
	}

	/// Writes {base, token, bundleId} into the guest bundle so the injected dylib can read it.
	static func writeConfig(_ cfg: [String: String], into appBundle: URL) {
		guard let data = try? PropertyListSerialization.data(fromPropertyList: cfg, format: .xml, options: 0) else { return }
		try? data.write(to: appBundle.appendingPathComponent("AssignNotify.plist"))
	}
}
