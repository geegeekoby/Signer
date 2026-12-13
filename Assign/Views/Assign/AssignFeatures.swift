//
//  AssignFeatures.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  App ID usage, expiry reminders, opening files from other apps, Shortcuts,
//  batch signing, backup and restore, and the health check.
//

import SwiftUI
import CoreData
import CryptoKit
import CommonCrypto
import UserNotifications
import UniformTypeIdentifiers
import AppIntents
import Zip

// MARK: - App ID usage (free accounts: 10 App IDs a week, 3 active apps)

final class AppIDUsage: ObservableObject {
	static let shared = AppIDUsage()
	static let weeklyLimit = 10
	static let activeLimit = 3
	private static let key = "Assign.appIDUsage"

	@Published private(set) var entries: [String: Date] = [:]

	private init() {
		if let data = UserDefaults.standard.data(forKey: Self.key),
		   let decoded = try? JSONDecoder().decode([String: Date].self, from: data) {
			entries = decoded
		}
	}

	/// Called whenever Assign creates or reuses an App ID with Apple.
	func record(_ identifier: String) {
		DispatchQueue.main.async {
			if let existing = self.entries[identifier], Date().timeIntervalSince(existing) < 7 * 24 * 3600 { return }
			self.entries[identifier] = Date()
			if let data = try? JSONEncoder().encode(self.entries) {
				UserDefaults.standard.set(data, forKey: Self.key)
			}
		}
	}

	var usedThisWeek: Int {
		entries.values.filter { Date().timeIntervalSince($0) < 7 * 24 * 3600 }.count
	}

	func isNew(_ identifier: String) -> Bool {
		guard let date = entries[identifier] else { return true }
		return Date().timeIntervalSince(date) >= 7 * 24 * 3600
	}

	/// Apps signed with an Apple ID certificate that haven't expired yet.
	var activeApps: Int {
		let request = NSFetchRequest<Signed>(entityName: "Signed")
		let signed = (try? Storage.shared.context.fetch(request)) ?? []
		var ids = Set<String>()
		for app in signed {
			guard let cert = Storage.shared.getCertificate(from: app),
				  cert.nickname?.hasPrefix("Apple ID") == true,
				  (cert.expiration ?? .distantPast) > Date(),
				  let id = app.identifier else { continue }
			ids.insert(id)
		}
		return ids.count
	}

	/// .appex bundles inside an app (each would need its own App ID).
	static func extensionCount(for app: AppInfoPresentable) -> Int {
		guard let dir = Storage.shared.getAppDirectory(for: app) else { return 0 }
		var count = 0
		for folder in ["PlugIns", "Extensions"] {
			let url = dir.appendingPathComponent(folder)
			let items = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
			count += items.filter { $0.hasSuffix(".appex") }.count
		}
		return count
	}
}

/// Compact counter: App IDs this week and active apps.
struct AssignUsageView: View {
	@ObservedObject private var usage = AppIDUsage.shared
	var onDark = false

	var body: some View {
		let used = usage.usedThisWeek
		let active = usage.activeApps
		HStack(spacing: AssignTheme.Space.s) {
			AssignBadge(
				text: String.localized("App IDs %lld/%lld", arguments: used, AppIDUsage.weeklyLimit),
				systemImage: "number",
				tone: used >= AppIDUsage.weeklyLimit ? .danger : (used >= AppIDUsage.weeklyLimit - 2 ? .warning : .info),
				onDark: onDark
			)
			AssignBadge(
				text: String.localized("Active %lld/%lld", arguments: active, AppIDUsage.activeLimit),
				systemImage: "app.badge",
				tone: active >= AppIDUsage.activeLimit ? .warning : .info,
				onDark: onDark
			)
		}
		.accessibilityElement(children: .combine)
		.accessibilityLabel(Text(String.localized("%lld of %lld App IDs used this week, %lld of %lld active apps", arguments: used, AppIDUsage.weeklyLimit, active, AppIDUsage.activeLimit)))
	}
}

// MARK: - Expiry reminders

enum ExpiryReminders {
	private static let prefix = "Assign.expiry."

	/// Schedules one notification a day before each signed app expires.
	static func reschedule() {
		let center = UNUserNotificationCenter.current()
		center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
			guard granted else { return }
			DispatchQueue.main.async {
				let request = NSFetchRequest<Signed>(entityName: "Signed")
				let signed = (try? Storage.shared.context.fetch(request)) ?? []
				var items: [UNNotificationRequest] = []
				for app in signed {
					guard let uuid = app.uuid,
						  let expires = Storage.shared.getCertificate(from: app)?.expiration else { continue }
					let fire = expires.addingTimeInterval(-24 * 3600)
					guard fire > Date() else { continue }
					let content = UNMutableNotificationContent()
					content.title = String.localized("%@ expires tomorrow", arguments: app.name ?? "App")
					content.body = String.localized("Open Assign and tap Refresh all to keep it working.")
					content.sound = .default
					let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
					items.append(UNNotificationRequest(identifier: prefix + uuid, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
				}
				center.getPendingNotificationRequests { pending in
					let old = pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
					center.removePendingNotificationRequests(withIdentifiers: old)
					items.forEach { center.add($0) }
				}
			}
		}
	}

	/// Re-signs and reinstalls every tracked app now.
	static func refreshAll() {
		AssignHaptics.tap()
		Task { await AutoRefreshManager.shared.handleURL(all: true, close: false) }
	}
}

// MARK: - Files opened from other apps and Shortcuts

extension Notification.Name {
	static let assignOpenedFiles = Notification.Name("Assign.openedFiles")
}

extension AssignDrop {
	static let openableExtensions: Set<String> = ["ipa", "tipa", "p12", "mobileprovision", "dylib", "deb"]

	/// Copies a file opened from Files or the share sheet, then hands it to the drop-options sheet.
	static func openFromOutside(_ url: URL, intent: SignIntent? = nil) {
		guard openableExtensions.contains(url.pathExtension.lowercased()) else { return }
		let scoped = url.startAccessingSecurityScopedResource()
		defer { if scoped { url.stopAccessingSecurityScopedResource() } }
		let folder = FileManager.default.temporaryDirectory
			.appendingPathComponent("AssignOpen", isDirectory: true)
			.appendingPathComponent(UUID().uuidString, isDirectory: true)
		let target = folder.appendingPathComponent(url.lastPathComponent)
		do {
			try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
			try FileManager.default.copyItem(at: url, to: target)
		} catch {
			return
		}
		var info: [String: Any] = [:]
		if let intent { info["intent"] = intent == .install ? "install" : (intent == .share ? "share" : "another") }
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
			NotificationCenter.default.post(name: .assignOpenedFiles, object: [target], userInfo: info)
		}
	}
}

struct RefreshAllAppsIntent: AppIntent {
	static var title: LocalizedStringResource = "Refresh all apps"
	static var description = IntentDescription("Re-signs and reinstalls every app Assign tracks.")
	static var openAppWhenRun: Bool = true

	@MainActor
	func perform() async throws -> some IntentResult {
		await AutoRefreshManager.shared.handleURL(all: true, close: false)
		return .result()
	}
}

struct SignAndInstallFileIntent: AppIntent {
	static var title: LocalizedStringResource = "Sign and install file"
	static var description = IntentDescription("Opens an .ipa in Assign's signing screen, ready to sign and install.")
	static var openAppWhenRun: Bool = true

	@Parameter(title: "App file", supportedTypeIdentifiers: ["com.apple.itunes.ipa", "com.geegeekoby.assign.ipa", "com.geegeekoby.assign.tipa", "public.data"])
	var file: IntentFile

	@MainActor
	func perform() async throws -> some IntentResult {
		let name = file.filename.isEmpty ? "App.ipa" : file.filename
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AssignIntent_\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let url = folder.appendingPathComponent(name.hasSuffix(".ipa") || name.hasSuffix(".tipa") ? name : name + ".ipa")
		try file.data.write(to: url)
		AssignDrop.openFromOutside(url, intent: .install)
		return .result()
	}
}

struct AssignShortcuts: AppShortcutsProvider {
	static var appShortcuts: [AppShortcut] {
		AppShortcut(intent: RefreshAllAppsIntent(), phrases: ["Refresh all apps in \(.applicationName)"], shortTitle: "Refresh all apps", systemImageName: "arrow.clockwise")
		AppShortcut(intent: SignAndInstallFileIntent(), phrases: ["Sign and install a file with \(.applicationName)"], shortTitle: "Sign and install file", systemImageName: "signature")
	}
}

// MARK: - Batch signing

struct BatchSignView: View {
	@Environment(\.dismiss) private var dismiss
	@ObservedObject private var appleID = AppleIDManager.shared
	@AppStorage("Assign.selectedCert") private var storedCert: Int = 0
	let apps: [AppInfoPresentable]

	private enum Method: Hashable { case appleID, certificate }
	private enum ItemState: Equatable { case waiting, working, done, failed(String) }

	@State private var method: Method = AppleIDManager.shared.signedInAppleID != nil ? .appleID : .certificate
	@State private var states: [ItemState] = []
	@State private var running = false
	@State private var finished = false

	private var certificate: CertificatePair? { Storage.shared.getCertificate(for: storedCert) }
	private var doneCount: Int { states.filter { if case .done = $0 { return true }; if case .failed = $0 { return true }; return false }.count }

	var body: some View {
		NavigationView {
			VStack(spacing: 0) {
				List {
					Section {
						Picker(String.localized("Sign with"), selection: $method) {
							Text(String.localized("Apple ID")).tag(Method.appleID)
							Text(String.localized("Certificate")).tag(Method.certificate)
						}
						.pickerStyle(.segmented)
						.disabled(running || finished)
						if method == .appleID && apps.count > 1 {
							Text(String.localized("Uses up to %lld App IDs. You have %lld left this week.", arguments: apps.count, max(0, AppIDUsage.weeklyLimit - AppIDUsage.shared.usedThisWeek)))
								.font(.footnote)
								.foregroundStyle(apps.count > AppIDUsage.weeklyLimit - AppIDUsage.shared.usedThisWeek ? AssignTheme.warning : Color.secondary)
						}
						if running || finished {
							ProgressView(value: Double(doneCount), total: Double(max(apps.count, 1)))
								.tint(AssignTheme.accent)
						}
					}
					Section {
						ForEach(apps.indices, id: \.self) { i in
							HStack(spacing: AssignTheme.Space.m) {
								FRAppIconView(app: apps[i], size: 36)
								VStack(alignment: .leading, spacing: 2) {
									Text(apps[i].name ?? "App").font(AssignFont.rowTitle).lineLimit(1)
									if i < states.count, case .failed(let message) = states[i] {
										Text(message).font(.caption).foregroundStyle(AssignTheme.danger).lineLimit(2)
									}
								}
								Spacer()
								_icon(i < states.count ? states[i] : .waiting)
							}
						}
					} header: {
						Text(String.localized("%lld apps", arguments: apps.count))
					}
				}
				Button {
					if finished { dismiss() } else { _run() }
				} label: {
					Text(finished ? String.localized("Done") : (running ? String.localized("Signing %lld of %lld…", arguments: min(doneCount + 1, apps.count), apps.count) : String.localized("Sign All")))
				}
				.buttonStyle(AssignPrimaryButtonStyle())
				.disabled(running || (method == .appleID && appleID.signedInAppleID == nil) || (method == .certificate && certificate == nil))
				.padding(AssignTheme.Space.l)
				.background(.bar)
			}
			.navigationTitle(String.localized("Sign All"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(String.localized("Close")) { dismiss() }.disabled(running)
				}
			}
			.onAppear { states = Array(repeating: .waiting, count: apps.count) }
		}
	}

	@ViewBuilder private func _icon(_ state: ItemState) -> some View {
		switch state {
		case .waiting: Image(systemName: "circle").foregroundStyle(.secondary)
		case .working: ProgressView()
		case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(AssignTheme.success)
		case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(AssignTheme.danger)
		}
	}

	private func _run() {
		running = true
		Task { @MainActor in
			for i in apps.indices {
				states[i] = .working
				do {
					try await _sign(apps[i])
					states[i] = .done
				} catch {
					states[i] = .failed(error.localizedDescription)
				}
			}
			running = false
			finished = true
			AssignHaptics.success()
			ExpiryReminders.reschedule()
		}
	}

	@MainActor
	private func _sign(_ app: AppInfoPresentable) async throws {
		var options = OptionsManager.shared.options
		options.post_installAppAfterSigned = false
		options.post_deleteAppAfterSigned = false
		var cert = certificate
		if method == .appleID {
			guard let original = app.identifier else { throw AppleIDError.parse("bundle identifier") }
			let identity = try await appleID.prepareIdentity(originalBundleID: original, appName: app.name ?? "App")
			options.appIdentifier = identity.bundleIdentifier
			options.signingOption = .default
			if identity.isFreeTeam {
				options.removeFiles = Array(Set(options.removeFiles + ["PlugIns", "Extensions"]))
			}
			cert = identity.certificate
		}
		let signingCert = cert
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			FR.signPackageFile(app, using: options, icon: nil, certificate: signingCert) { error in
				if let error { continuation.resume(throwing: error) } else { continuation.resume() }
			}
		}
	}
}

// MARK: - Backup and restore

enum AssignBackup {
	struct CertEntry: Codable { var nickname: String?; var password: String?; var p12: Data; var provision: Data }
	struct AppEntry: Codable { var name: String?; var identifier: String?; var version: String?; var signed: Bool }
	enum BackupError: LocalizedError {
		case badPassword, missing(String)
		var errorDescription: String? {
			switch self {
			case .badPassword: return .localized("That password doesn't open this backup.")
			case .missing(let what): return .localized("The backup is missing %@.", arguments: what)
			}
		}
	}

	private static func _key(_ password: String, salt: Data) -> SymmetricKey {
		var derived = Data(count: 32)
		let count = password.utf8.count
		_ = derived.withUnsafeMutableBytes { out in
			salt.withUnsafeBytes { saltBytes in
				CCKeyDerivationPBKDF(
					CCPBKDFAlgorithm(kCCPBKDF2), password, count,
					saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
					CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 200_000,
					out.bindMemory(to: UInt8.self).baseAddress, 32
				)
			}
		}
		return SymmetricKey(data: derived)
	}

	/// Writes a .zip with settings, encrypted certificates and the library index. Returns its URL.
	@MainActor
	static func export(password: String) throws -> URL {
		let fm = FileManager.default
		let work = fm.temporaryDirectory.appendingPathComponent("AssignBackup_\(UUID().uuidString)", isDirectory: true)
		let folder = work.appendingPathComponent("AssignBackup", isDirectory: true)
		try fm.createDirectory(at: folder, withIntermediateDirectories: true)

		let settings = UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasPrefix("Assign.") }
		let settingsData = try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0)
		try settingsData.write(to: folder.appendingPathComponent("settings.plist"))

		var certs: [CertEntry] = []
		for cert in Storage.shared.getAllCertificates() {
			guard let p12 = Storage.shared.getFile(.certificate, from: cert).flatMap({ try? Data(contentsOf: $0) }),
				  let provision = Storage.shared.getFile(.provision, from: cert).flatMap({ try? Data(contentsOf: $0) }) else { continue }
			certs.append(CertEntry(nickname: cert.nickname, password: cert.password, p12: p12, provision: provision))
		}
		var salt = Data(count: 16)
		_ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
		let sealed = try AES.GCM.seal(try JSONEncoder().encode(certs), using: _key(password, salt: salt))
		guard let combined = sealed.combined else { throw BackupError.missing("certificates") }
		try combined.write(to: folder.appendingPathComponent("certificates.enc"))
		try salt.write(to: folder.appendingPathComponent("certificates.salt"))

		var apps: [AppEntry] = []
		let signed = (try? Storage.shared.context.fetch(NSFetchRequest<Signed>(entityName: "Signed"))) ?? []
		let imported = (try? Storage.shared.context.fetch(NSFetchRequest<Imported>(entityName: "Imported"))) ?? []
		apps += signed.map { AppEntry(name: $0.name, identifier: $0.identifier, version: $0.version, signed: true) }
		apps += imported.map { AppEntry(name: $0.name, identifier: $0.identifier, version: $0.version, signed: false) }
		try JSONEncoder().encode(apps).write(to: folder.appendingPathComponent("library.json"))

		let stamp = Date().formatted(.iso8601.year().month().day())
		let zip = work.appendingPathComponent("Assign-Backup-\(stamp).zip")
		try Zip.zipFiles(paths: [folder], zipFilePath: zip, password: nil, progress: nil)
		return zip
	}

	/// Restores settings and certificates. Returns (certificates added, apps listed in the backup).
	@MainActor
	static func restore(from zip: URL, password: String) throws -> (Int, Int) {
		let fm = FileManager.default
		let scoped = zip.startAccessingSecurityScopedResource()
		defer { if scoped { zip.stopAccessingSecurityScopedResource() } }
		let work = fm.temporaryDirectory.appendingPathComponent("AssignRestore_\(UUID().uuidString)", isDirectory: true)
		try fm.createDirectory(at: work, withIntermediateDirectories: true)
		try Zip.unzipFile(zip, destination: work, overwrite: true, password: nil)
		let folder = fm.fileExists(atPath: work.appendingPathComponent("AssignBackup").path) ? work.appendingPathComponent("AssignBackup") : work

		guard let encrypted = try? Data(contentsOf: folder.appendingPathComponent("certificates.enc")),
			  let salt = try? Data(contentsOf: folder.appendingPathComponent("certificates.salt")) else { throw BackupError.missing("certificates") }
		let box = try AES.GCM.SealedBox(combined: encrypted)
		guard let plain = try? AES.GCM.open(box, using: _key(password, salt: salt)) else { throw BackupError.badPassword }
		let certs = try JSONDecoder().decode([CertEntry].self, from: plain)

		if let data = try? Data(contentsOf: folder.appendingPathComponent("settings.plist")),
		   let settings = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
			for (key, value) in settings where key.hasPrefix("Assign.") { UserDefaults.standard.set(value, forKey: key) }
		}

		let existing = Set(Storage.shared.getAllCertificates().compactMap(\.nickname))
		var added = 0
		for (index, cert) in certs.enumerated() {
			if let name = cert.nickname, existing.contains(name) { continue }
			let dir = work.appendingPathComponent("cert\(index)", isDirectory: true)
			try fm.createDirectory(at: dir, withIntermediateDirectories: true)
			let p12URL = dir.appendingPathComponent("cert.p12")
			let provisionURL = dir.appendingPathComponent("cert.mobileprovision")
			try cert.p12.write(to: p12URL)
			try cert.provision.write(to: provisionURL)
			FR.handleCertificateFiles(p12URL: p12URL, provisionURL: provisionURL, p12Password: cert.password ?? "", certificateName: cert.nickname ?? "") { _ in }
			added += 1
		}
		let apps = (try? JSONDecoder().decode([AppEntry].self, from: Data(contentsOf: folder.appendingPathComponent("library.json")))) ?? []
		return (added, apps.count)
	}
}

struct BackupView: View {
	@State private var password = ""
	@State private var restorePassword = ""
	@State private var importing = false
	@State private var message: String?
	@State private var errorText: String?

	var body: some View {
		Form {
			Section {
				SecureField(String.localized("Backup password"), text: $password)
				Button {
					errorText = nil
					do {
						let zip = try AssignBackup.export(password: password)
						AssignHaptics.success()
						UIActivityViewController.show(activityItems: [zip])
					} catch {
						errorText = error.localizedDescription
					}
				} label: {
					Label(String.localized("Export Backup"), systemImage: "square.and.arrow.up")
				}
				.disabled(password.count < 4)
			} header: {
				Text(String.localized("Back up"))
			} footer: {
				Text(String.localized("Settings, certificates and the library list go into one .zip. Certificates are encrypted with this password. App files aren't included."))
			}

			Section {
				SecureField(String.localized("Backup password"), text: $restorePassword)
				Button {
					importing = true
				} label: {
					Label(String.localized("Restore from Backup…"), systemImage: "square.and.arrow.down")
				}
				.disabled(restorePassword.isEmpty)
			} header: {
				Text(String.localized("Restore"))
			}

			if let message {
				Section { Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(AssignTheme.success) }
			}
			if let errorText {
				Section { AssignErrorCard(title: String.localized("Backup didn't work"), message: errorText).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
			}
		}
		.navigationTitle(String.localized("Backup & Restore"))
		.fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { result in
			errorText = nil
			do {
				let (certs, apps) = try AssignBackup.restore(from: try result.get(), password: restorePassword)
				AssignHaptics.success()
				message = String.localized("Restored settings and %lld certificates. The backup listed %lld apps.", arguments: certs, apps)
			} catch {
				AssignHaptics.error()
				errorText = error.localizedDescription
			}
		}
	}
}

// MARK: - Health check

struct HealthCheckView: View {
	@ObservedObject private var manager = DirectInstallManager.shared
	@ObservedObject private var appleID = AppleIDManager.shared
	@ObservedObject private var usage = AppIDUsage.shared
	@AppStorage("Assign.selectedCert") private var storedCert: Int = 0
	@State private var guideStart: SetupStep.Item?
	@State private var certAdding = false

	var body: some View {
		let states = SetupStep.states(manager, appleID)
		let cert = Storage.shared.getCertificate(for: storedCert)
		let days = AssignExpiry.daysLeft(cert?.expiration)
		Form {
			Section {
				ForEach(SetupStep.allCases) { step in
					_row(step.title, ok: states[step.rawValue], detail: states[step.rawValue] ? String.localized("OK") : step.subtitle) {
						guideStart = SetupStep.Item(step: step)
					}
				}
			} header: {
				Text(String.localized("Setup"))
			}

			Section {
				_row(String.localized("Certificate"), ok: cert != nil && (days ?? -1) >= 0 && cert?.revoked != true,
					 detail: cert == nil ? String.localized("No certificate selected") : AssignExpiry.label(days: days, revoked: cert?.revoked == true)) {
					if appleID.signedInAppleID != nil { guideStart = SetupStep.Item(step: .appleID) } else { certAdding = true }
				}
				_row(String.localized("App IDs this week"), ok: usage.usedThisWeek < AppIDUsage.weeklyLimit,
					 detail: String.localized("%lld of %lld used", arguments: usage.usedThisWeek, AppIDUsage.weeklyLimit), fix: nil)
				_row(String.localized("Active apps"), ok: usage.activeApps <= AppIDUsage.activeLimit,
					 detail: String.localized("%lld of %lld", arguments: usage.activeApps, AppIDUsage.activeLimit), fix: nil)
			} header: {
				Text(String.localized("Signing"))
			}

			Section {
				ConnectionTestView()
			} header: {
				Text(String.localized("Install checks"))
			} footer: {
				Text(String.localized("Runs each on-device install step: VPN, lockdown, pairing, device info and AFC."))
			}
		}
		.navigationTitle(String.localized("Health Check"))
		.assignTabBarClearance()
		.onAppear { manager.refreshVPN() }
		.sheet(item: $guideStart, onDismiss: { manager.refreshVPN() }) { item in SetupGuideView(start: item.step) }
		.sheet(isPresented: $certAdding) { CertificatesAddView() }
	}

	private func _row(_ title: String, ok: Bool, detail: String, fix: (() -> Void)?) -> some View {
		HStack(spacing: AssignTheme.Space.m) {
			Image(systemName: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
				.foregroundStyle(ok ? AssignTheme.success : AssignTheme.danger)
				.font(.title3)
			VStack(alignment: .leading, spacing: 2) {
				Text(title).font(AssignFont.rowTitle)
				Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
			}
			Spacer(minLength: 0)
			if !ok, let fix {
				Button(String.localized("Fix it"), action: fix)
					.buttonStyle(AssignPillButtonStyle(prominent: false))
			}
		}
		.accessibilityElement(children: .combine)
	}
}
