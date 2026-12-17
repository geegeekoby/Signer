//
//  AppleIDManager.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Ties sign-in, device registration, certificate, App ID and profile creation together
//  and hands the result to Assign's existing (zsign) signing + install flow as a normal certificate.
//

import Foundation
import Security
import NimbleExtensions
import UIKit
import OSLog

/// Assign's prepared signing identity for one bundle identifier.
struct AppleIDSigningIdentity {
	let certificate: CertificatePair
	let bundleIdentifier: String
	let isFreeTeam: Bool
	/// Serial of the development certificate the profile was prepared for (hex, no leading zeros).
	var certificateSerial: String? = nil
}

@MainActor
final class AppleIDManager: ObservableObject {
	static let shared = AppleIDManager()

	private struct Credentials: Codable { var appleID: String; var password: String }
	private struct StoredSession: Codable {
		var gsa: GSASession
		var xcodeToken: String
		var teamID: String?
		var teamName: String?
		var teamIsFree: Bool?
	}
	private struct StoredKey: Codable { var serial: String; var der: Data }
	struct AppIDQuota: Equatable {
		let limit: Int
		let used: Int
		/// When the oldest App ID in the 7-day window frees its slot (its creation + 7 days).
		let nextFree: Date?
		var left: Int { max(0, limit - used) }
	}

	@Published private(set) var signedInAppleID: String?
	@Published private(set) var teamName: String?
	@Published private(set) var teamID: String?
	/// False for a paid team. Nil until a session is stored; signing then treats the team as free.
	@Published private(set) var teamIsFree: Bool?
	@Published var status: String?
	/// Free-account App ID allowance for the last 7 days. Nil when unknown or the team isn't free.
	@Published private(set) var appIDQuota: AppIDQuota?
	private var quotaRefresh: Task<Void, Never>?
	/// True during unattended refreshes: never wait for a 2FA code nobody will see.
	var unattended = false
	@Published var pendingTwoFactor: TwoFactorRequest?
	private var twoFactorContinuation: CheckedContinuation<TwoFactorAction, Error>?

	private init() {
		if let s = AppleIDKeychain.getCodable(StoredSession.self, "session") {
			signedInAppleID = s.gsa.appleID
			teamName = s.teamName
			teamID = s.teamID
			teamIsFree = s.teamIsFree
		}
	}

	// MARK: Retry protection
	/// Times of recent failed password sign-ins / 2FA failures. Never auto-retried; manual retries are slowed down.
	private var recentFailures: [Date] = []
	private var blockedUntil = Date.distantPast
	private var isSigningIn = false

	private func recentFailureCount() -> Int {
		recentFailures.removeAll { Date().timeIntervalSince($0) > 30 * 60 }
		return recentFailures.count
	}

	/// Seconds the user must still wait before another sign-in attempt is allowed.
	var retryWaitSeconds: Int {
		max(0, Int(blockedUntil.timeIntervalSinceNow.rounded(.up)))
	}

	/// After repeated failures, the UI asks the user to confirm before trying again.
	var needsRetryConfirmation: Bool { recentFailureCount() >= 2 }

	private func recordFailure() {
		recentFailures.append(Date())
		// 15 s, 30 s, 60 s … up to 15 minutes.
		let delay = min(15.0 * pow(2.0, Double(recentFailureCount() - 1)), 15 * 60)
		blockedUntil = Date().addingTimeInterval(delay)
	}

	private func isAuthFailure(_ error: Error) -> Bool {
		guard let e = error as? AppleIDError else { return false }
		switch e {
		case .auth, .badCode, .unsupportedStep: return true
		case .http(let c, _): return c == 401 || c == 403 || c == 429
		default: return false
		}
	}

	// MARK: Sign in / out
	/// Interactive sign-in from the UI. Applies the retry cooldown; failures are never retried automatically.
	func signIn(appleID: String, password: String) async throws {
		let wait = retryWaitSeconds
		if wait > 0 { throw AppleIDError.retryLater(wait) }
		guard !isSigningIn else { throw AppleIDError.cancelled }
		isSigningIn = true
		defer { isSigningIn = false }
		do {
			try await performSignIn(appleID: appleID, password: password)
			recentFailures.removeAll()
			blockedUntil = .distantPast
		} catch {
			if isAuthFailure(error) { recordFailure() }
			throw error
		}
	}

	private func performSignIn(appleID: String, password: String) async throws {
		status = .localized("Signing in…")
		defer { status = nil }
		let gsa = GSAClient()
		let session = try await gsa.login(username: appleID, password: password) { [weak self] request in
			guard let self else { throw AppleIDError.cancelled }
			return try await self.askForTwoFactor(request)
		}
		let token = try await gsa.appToken("com.apple.gs.xcode.auth", session: session)
		var stored = StoredSession(gsa: session, xcodeToken: token)
		let dev = DeveloperServicesClient(adsid: session.adsid, xcodeToken: token)
		let teams = try await dev.listTeams()
		guard let team = teams.first else {
			throw AppleIDError.noTeam
		}
		stored.teamID = team.teamID
		stored.teamName = team.name
		stored.teamIsFree = team.isFree
		AppleIDKeychain.setCodable(Credentials(appleID: appleID, password: password), for: "credentials")
		AppleIDKeychain.setCodable(stored, for: "session")
		signedInAppleID = session.appleID
		teamName = team.name
		teamID = team.teamID
		teamIsFree = team.isFree
	}

	func signOut() {
		// Keep the anisette machine identity so the next sign-in looks like the same device to Apple.
		for account in ["credentials", "session"] { AppleIDKeychain.remove(account) }
		signedInAppleID = nil
		teamName = nil
		teamID = nil
		teamIsFree = nil
		appIDQuota = nil
		Task { await AnisetteProvider.shared.reset() }
	}

	// MARK: 2FA bridge to the UI
	private func askForTwoFactor(_ request: TwoFactorRequest) async throws -> TwoFactorAction {
		if unattended { throw AppleIDError.twoFactorRequired }
		return try await withCheckedThrowingContinuation { cont in
			self.twoFactorContinuation = cont
			self.pendingTwoFactor = request
		}
	}

	func answerTwoFactor(_ action: TwoFactorAction?) {
		let cont = twoFactorContinuation
		twoFactorContinuation = nil
		pendingTwoFactor = nil
		if let action { cont?.resume(returning: action) } else { cont?.resume(throwing: AppleIDError.cancelled) }
	}

	// MARK: Session helpers
	/// True only when Apple says the stored token/session is no longer valid (not for network or other errors).
	private static func isTokenExpired(_ error: Error) -> Bool {
		guard let e = error as? AppleIDError else { return false }
		switch e {
		case .http(let c, _): return c == 401 || c == 403
		case .developer(let c, let m):
			let l = m.lowercased()
			return c == 1100 || l.contains("session") || l.contains("expired") || l.contains("authenticat")
		default: return false
		}
	}

	/// Returns a developer client that reuses the stored session tokens. Only when Apple reports the token
	/// as expired does Assign sign in once more with the saved password; any failure there is reported, never retried.
	private func developerClient() async throws -> (DeveloperServicesClient, StoredSession) {
		guard var stored = AppleIDKeychain.getCodable(StoredSession.self, "session") else { throw AppleIDError.notSignedIn }
		var dev = DeveloperServicesClient(adsid: stored.gsa.adsid, xcodeToken: stored.xcodeToken)
		do {
			_ = try await dev.listTeams()
		} catch {
			guard Self.isTokenExpired(error) else { throw error }
			guard let creds = AppleIDKeychain.getCodable(Credentials.self, "credentials") else { throw AppleIDError.sessionExpired }
			guard !isSigningIn else { throw AppleIDError.cancelled }
			isSigningIn = true
			defer { isSigningIn = false }
			do {
				try await performSignIn(appleID: creds.appleID, password: creds.password)
			} catch {
				// A saved password that Apple now rejects must not be sent again on every refresh.
				if isAuthFailure(error) { AppleIDKeychain.remove("credentials") }
				throw error
			}
			guard let fresh = AppleIDKeychain.getCodable(StoredSession.self, "session") else { throw AppleIDError.notSignedIn }
			stored = fresh
			dev = DeveloperServicesClient(adsid: stored.gsa.adsid, xcodeToken: stored.xcodeToken)
		}
		return (dev, stored)
	}

	// MARK: App ID allowance
	/// Reads how many of a free account's 10 weekly App IDs are left. Uses the stored session only: it never
	/// signs in again, and any failure just hides the counter.
	func refreshAppIDQuota() async {
		guard let stored = AppleIDKeychain.getCodable(StoredSession.self, "session"), let teamID = stored.teamID,
			  stored.teamIsFree ?? true else { appIDQuota = nil; return }
		let dev = DeveloperServicesClient(adsid: stored.gsa.adsid, xcodeToken: stored.xcodeToken)
		guard let q = try? await dev.appIDQuota(teamID: teamID) else { return }
		let used = q.available.map { max(0, q.limit - $0) } ?? q.expirations.count
		appIDQuota = AppIDQuota(limit: q.limit, used: min(used, q.limit), nextFree: q.expirations.first)
	}

	/// Refreshes the allowance shortly after App IDs were created, so a burst of signing makes one request.
	private func scheduleAppIDQuotaRefresh() {
		quotaRefresh?.cancel()
		quotaRefresh = Task { [weak self] in
			try? await Task.sleep(nanoseconds: 1_500_000_000)
			guard !Task.isCancelled else { return }
			await self?.refreshAppIDQuota()
		}
	}

	/// Devices already registered on the signed-in team.
	func registeredDevices() async throws -> [DevDevice] {
		let (dev, stored) = try await developerClient()
		guard let teamID = stored.teamID else { throw AppleIDError.noTeam }
		return try await dev.listDevices(teamID: teamID)
	}

	/// Reuses Assign's development certificate for the team if Apple still lists it, otherwise makes a new one.
	/// `replacingHost` is set only by Re-sign Assign, which is about to install the new certificate over
	/// the running copy. Every other caller leaves that certificate in place: revoking it (the Windows
	/// installer names the machine "AssignInstaller") would make guests unloadable and leave nothing to reinstall.
	private func ensureCertificateKey(dev: DeveloperServicesClient, teamID: String, replacingHost: Bool) async throws -> Data {
		let account = "key.\(teamID)"
		let certs = try await dev.listCerts(teamID: teamID)
		if let stored = AppleIDKeychain.getCodable(StoredKey.self, account),
		   certs.contains(where: { $0.serial.caseInsensitiveCompare(stored.serial) == .orderedSame }) {
			return stored.der
		}
		let key = try CSRBuilder.generateKey()
		let csr = try CSRBuilder.makeCSR(for: key.privateKey, commonName: "Assign")
		let machineName = "Assign - " + UIDevice.current.name
		let serial: String
		do {
			serial = try await dev.submitCSR(teamID: teamID, csrPEM: csr, machineName: machineName)
		} catch {
			// Free accounts can hold very few development certs. Only revoke ones Assign itself made,
			// and not the one this running copy was signed with unless we are replacing that copy.
			let victims = HostCertPolicy.revocableSerials(
				certs: certs.map { ($0.serial, $0.machineName) },
				hostSerials: Self.hostProfileCertificateSerials(),
				replacingHost: replacingHost
			)
			guard !victims.isEmpty else {
				if !replacingHost && !Self.hostProfileCertificateSerials().isEmpty {
					throw AppleIDError.developer(0, "This Apple ID's only development certificate is the one this copy of Assign was signed with. Re-sign Assign to replace it, then sign the app again. Assign did not revoke it (assign-host-certificate).")
				}
				throw error
			}
			for victim in victims { try await dev.revokeCert(teamID: teamID, serial: victim) }
			serial = try await dev.submitCSR(teamID: teamID, csrPEM: csr, machineName: machineName)
		}
		AppleIDKeychain.setCodable(StoredKey(serial: serial, der: key.privateKeyDER), for: account)
		return key.privateKeyDER
	}

	/// Folders removed before free-account signing. Each extension, watch app or App Clip would need
	/// its own App ID and profile (free accounts get 10 App IDs a week), so they're stripped rather
	/// than shipped with a profile that doesn't match them, which iOS rejects.
	static let freeTeamStrippedFolders = ["PlugIns", "Extensions", "Watch", "AppClips"]

	/// Upper-case hex without leading zeros, so Apple's serial strings and certificate serial bytes compare equal.
	nonisolated static func normalizeSerial(_ hex: String) -> String { SerialHex.normalize(hex) }

	/// The development key saved for the signed-in team. Does not create or revoke a certificate.
	func savedDevelopmentKey() -> (serial: String, pem: String)? {
		let session = AppleIDKeychain.getCodable(StoredSession.self, "session")
		guard let team = teamID ?? session?.teamID,
			  let stored = AppleIDKeychain.getCodable(StoredKey.self, "key.\(team)")
		else { return nil }
		return (Self.normalizeSerial(stored.serial), CSRBuilder.pem(stored.der, label: "RSA PRIVATE KEY"))
	}

	/// Serials of the development certificates inside the running Assign's own embedded profile,
	/// i.e. the certificates iOS will accept for code loaded into this process.
	nonisolated static func hostProfileCertificateSerials() -> [String] {
		guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
			  let data = try? Data(contentsOf: url),
			  let start = data.range(of: Data("<?xml".utf8)),
			  let end = data.range(of: Data("</plist>".utf8), options: .backwards),
			  start.lowerBound < end.upperBound,
			  let dict = try? PropertyListSerialization.propertyList(from: Data(data[start.lowerBound..<end.upperBound]), options: [], format: nil) as? [String: Any],
			  let certs = dict["DeveloperCertificates"] as? [Data]
		else { return [] }
		return certs.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }.compactMap { cert -> String? in
			guard let serial = SecCertificateCopySerialNumberData(cert, nil) as Data? else { return nil }
			return normalizeSerial(serial.map { String(format: "%02X", $0) }.joined())
		}
	}

	/// Bundle ID used for an app under this team. A free team can't claim an ID another developer
	/// registered, so the team ID is appended. A paid team keeps the original ID. PPQ Protection
	/// is a separate option and only appends its random string for certificate signing.
	func bundleIdentifier(for original: String, teamID: String, freeTeam: Bool) -> String {
		ResignEntitlements.signedBundleIdentifier(original: original, teamID: teamID, freeTeam: freeTeam)
	}

	// MARK: App ID fallback
	private static let resolvedIdentifiersKey = "Assign.appleID.resolvedBundleIDs"
	private static let identifierOverridesKey = "Assign.appleID.bundleIDOverrides"

	private static func stringMap(_ key: String) -> [String: String] {
		(UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
	}

	/// The identifier typed on the Sign screen for this app (Apple ID signing), if any.
	static func identifierOverride(for original: String?) -> String? {
		guard let original, !original.isEmpty else { return nil }
		return stringMap(identifierOverridesKey)[original]
	}

	/// Saves (or clears, when empty or equal to the original) the identifier typed on the Sign screen.
	static func setIdentifierOverride(_ value: String?, for original: String?) {
		guard let original, !original.isEmpty else { return }
		var all = stringMap(identifierOverridesKey)
		let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
		if trimmed.isEmpty || trimmed == original {
			all.removeValue(forKey: original)
		} else {
			all[original] = trimmed
		}
		UserDefaults.standard.set(all, forKey: identifierOverridesKey)
	}

	/// The identifier a previous fallback ended up registering for this app, so refreshes reuse it.
	static func rememberedIdentifier(for original: String?) -> String? {
		guard let original, !original.isEmpty else { return nil }
		return stringMap(resolvedIdentifiersKey)[original]
	}

	static func rememberResolvedIdentifier(_ resolved: String?, for original: String) {
		var all = stringMap(resolvedIdentifiersKey)
		if let resolved, !resolved.isEmpty { all[original] = resolved } else { all.removeValue(forKey: original) }
		UserDefaults.standard.set(all, forKey: resolvedIdentifiersKey)
	}

	/// True when Apple refused an identifier because another developer owns it.
	static func isUnavailableIdentifierError(_ error: Error) -> Bool {
		guard case AppleIDError.developer(let code, let message) = error else { return false }
		if code == 9401 { return true }
		return message.lowercased().contains("not available")
	}

	/// <identifier>.<TEAMID>, unless it already ends with the team ID.
	static func teamSuffixedIdentifier(_ identifier: String, teamID: String) -> String {
		ResignEntitlements.signedBundleIdentifier(original: identifier, teamID: teamID, freeTeam: true)
	}

	/// Registers (or reuses) an App ID. If Apple says the identifier is not available (9401), retries
	/// with <identifier>.<TEAMID>, reusing that App ID when it already exists on the team.
	func ensureAppIDWithFallback(dev: DeveloperServicesClient, teamID: String, name: String, identifier: String) async throws -> DevAppID {
		do {
			return try await dev.ensureAppID(teamID: teamID, name: name, identifier: identifier)
		} catch {
			guard Self.isUnavailableIdentifierError(error) else { throw error }
			let fallback = Self.teamSuffixedIdentifier(identifier, teamID: teamID)
			guard fallback != identifier else { throw error }
			Logger.signing.info("App ID \(identifier, privacy: .public) is not available, using \(fallback, privacy: .public)")
			return try await dev.ensureAppID(teamID: teamID, name: name, identifier: fallback)
		}
	}

	/// Prepares a certificate + provisioning profile for one app and registers it with Assign's certificate store.
	/// - Parameter exactIdentifier: use the identifier as-is (used for Assign's own App ID in host mode).
	/// - Parameter targetDevice: when set, that device is registered on the team instead of this one (sign-only flow).
	/// - Parameter companions: entitlements of the main binary and kept extensions, keyed by original bundle ID.
	///   On a paid team, app groups and iCloud containers found there are registered before the profile is downloaded.
	func prepareIdentity(originalBundleID: String, appName: String, exactIdentifier: Bool = false, replacingHost: Bool = false, targetDevice: (name: String, udid: String)? = nil, companions: [String: [String: Any]] = [:]) async throws -> AppleIDSigningIdentity {
		defer { status = nil; scheduleAppIDQuotaRefresh() }
		status = .localized("Contacting Apple…")
		let (dev, stored) = try await developerClient()
		guard let teamID = stored.teamID else { throw AppleIDError.noTeam }

		if let targetDevice {
			status = .localized("Registering the other iPhone…")
			try await dev.ensureDevice(teamID: teamID, name: targetDevice.name, udid: targetDevice.udid)
		} else {
			status = .localized("Registering this device…")
			guard let udid = DeviceUDID.resolve()?.udid else { throw AppleIDError.noUDID }
			try await dev.ensureDevice(teamID: teamID, name: UIDevice.current.name, udid: udid)
		}

		status = .localized("Preparing certificate…")
		let keyDER = try await ensureCertificateKey(dev: dev, teamID: teamID, replacingHost: replacingHost)

		status = .localized("Creating App ID…")
		let freeTeam = stored.teamIsFree ?? true
		let defaultIdentifier = bundleIdentifier(for: originalBundleID, teamID: teamID, freeTeam: freeTeam)
		let requested: String
		if exactIdentifier {
			requested = originalBundleID
		} else if let custom = Self.identifierOverride(for: originalBundleID) {
			requested = custom
		} else if let remembered = Self.rememberedIdentifier(for: originalBundleID) {
			requested = remembered
		} else {
			requested = defaultIdentifier
		}
		// One fallback for every signing path: a taken ID (9401 / "not available") becomes <id>.<TEAMID>,
		// whether or not the team is already known to be free.
		let appID = try await ensureAppIDWithFallback(dev: dev, teamID: teamID, name: appName, identifier: requested)
		let identifier = appID.identifier
		if !exactIdentifier {
			Self.rememberResolvedIdentifier(identifier == defaultIdentifier ? nil : identifier, for: originalBundleID)
		}

		// Paid teams can register the groups and containers the profile is then allowed to grant.
		// A free team cannot; the signer drops those entitlements after reading the profile.
		if !exactIdentifier, stored.teamIsFree == false, !companions.isEmpty {
			status = .localized("Registering shared containers…")
			await registerSharedContainers(dev: dev, teamID: teamID, appIDID: appID.appIDID, companions: companions, originalBundleID: originalBundleID, signedBundleID: identifier)
		}

		status = .localized("Downloading provisioning profile…")
		let profile = try await dev.downloadProfile(teamID: teamID, appIDID: appID.appIDID)

		let cert = try await storeCertificate(keyDER: keyDER, profile: profile, nickname: "Apple ID • \(identifier)")
		let serial = AppleIDKeychain.getCodable(StoredKey.self, "key.\(teamID)")?.serial
		return AppleIDSigningIdentity(certificate: cert, bundleIdentifier: identifier, isFreeTeam: stored.teamIsFree ?? true, certificateSerial: serial.map(Self.normalizeSerial))
	}

	private func storeCertificate(keyDER: Data, profile: Data, nickname: String) async throws -> CertificatePair {
		for old in Storage.shared.getAllCertificates() where old.nickname == nickname {
			Storage.shared.deleteCertificate(for: old)
		}
		let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("AssignAppleID_\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: tmp) }
		// zsign accepts a PEM private key in place of a .p12 and picks the matching cert from the profile.
		let keyURL = tmp.appendingPathComponent("key.pem")
		let profileURL = tmp.appendingPathComponent("profile.mobileprovision")
		try Data(CSRBuilder.pem(keyDER, label: "RSA PRIVATE KEY").utf8).write(to: keyURL, options: .completeFileProtection)
		try profile.write(to: profileURL)
		let handler = CertificateFileHandler(key: keyURL, provision: profileURL, password: nil, nickname: nickname)
		try await handler.copy()
		try await handler.addToDatabase()
		// addCertificate saves on the calling context synchronously.
		guard let cert = Storage.shared.getAllCertificates().first(where: { $0.nickname == nickname }) else {
			throw AppleIDError.parse("certificate store")
		}
		return cert
	}

	// MARK: Sign & install
	/// Prepares an identity for the app and signs it with Assign's normal pipeline. Calls completion on the main queue.
	func signAndInstall(_ app: AppInfoPresentable, method: String = "off", freeAccountCompatibility: Bool? = nil, completion: @escaping (Error?) -> Void) {
		Task { @MainActor in
			do {
				guard let original = app.identifier else { throw AppleIDError.parse("bundle identifier") }
				let kept = NormalSignPlan.shared.normalKept(bundleId: original)
				let companions = BundleEntitlements.companions(app: app, kept: kept)
				let identity = try await prepareIdentity(originalBundleID: original, appName: app.name ?? "App", companions: companions)
				var options = OptionsManager.shared.options
				options.appIdentifier = identity.bundleIdentifier
				options.signingOption = .default
				// Embed Apple's profile. Signing rewrites keychain groups, and any app groups or iCloud
				// containers the profile actually lists, so they match this team and bundle ID.
				options.removeProvisioning = false
				options.mergeEntitlements = false
				options.appEntitlementsFile = nil
				options.freeAccountCompatibility = freeAccountCompatibility ?? identity.isFreeTeam
				options.post_installAppAfterSigned = true
				let normal = applyExtensionChoice(bundleId: original, app: app, isFreeTeam: identity.isFreeTeam, options: &options)
				if normal, let kept = NormalSignPlan.shared.normalKept(bundleId: original) {
					try await prepareExtensionProfiles(originalBundleID: original, signedBundleID: identity.bundleIdentifier, kept: kept, companions: companions)
				}
				NotificationsManager.shared.prepareSign(method: method, bundleId: original, name: app.name)
				status = .localized("Signing…")
				FR.signPackageFile(app, using: options, icon: nil, certificate: identity.certificate) { error in
					DispatchQueue.main.async {
						self.status = nil
						if error == nil {
							DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
								NotificationCenter.default.post(name: Notification.Name("Assign.installApp"), object: nil)
							}
						}
						completion(error)
					}
				}
			} catch {
				status = nil
				completion(error)
			}
		}
	}
	/// Applies the Sign screen choice to signing options.
	/// Local / Cloud (or no choice): the usual free-team strip. Normal: keep the ticked extensions,
	/// remove the unticked ones one by one.
	func applyExtensionChoice(bundleId: String?, app: AppInfoPresentable, isFreeTeam: Bool, options: inout Options) -> Bool {
		if let kept = NormalSignPlan.shared.normalKept(bundleId: bundleId) {
			let keep = Set(kept.map { $0.relativePath })
			let remove = AppExtensionScanner.extensions(in: app).map { $0.relativePath }.filter { !keep.contains($0) }
			options.removeFiles = Array(Set(options.removeFiles + remove))
			return true
		}
		if isFreeTeam {
			options.removeFiles = Array(Set(options.removeFiles + AppleIDManager.freeTeamStrippedFolders))
		}
		return false
	}

	/// Normal: register an App ID and fetch a profile for each kept extension, so each one is signed
	/// with a profile that matches it.
	func prepareExtensionProfiles(originalBundleID: String, signedBundleID: String, kept: [AppExtensionItem], companions: [String: [String: Any]] = [:]) async throws {
		guard !kept.isEmpty else { return }
		defer { scheduleAppIDQuotaRefresh() }
		let (dev, stored) = try await developerClient()
		guard let teamID = stored.teamID else { throw AppleIDError.noTeam }
		var profiles: [String: Data] = [:]
		for item in kept {
			guard let extID = item.bundleIdentifier else { continue }
			let newID = extID.replacingOccurrences(of: originalBundleID, with: signedBundleID)
			status = .localized("Preparing extension %@…", arguments: item.name)
			let appID = try await ensureAppIDWithFallback(dev: dev, teamID: teamID, name: item.name, identifier: newID)
			if appID.identifier != newID {
				Logger.signing.error("Extension \(newID, privacy: .public) was registered as \(appID.identifier, privacy: .public)")
			}
			if stored.teamIsFree == false, !companions.isEmpty {
				await registerSharedContainers(dev: dev, teamID: teamID, appIDID: appID.appIDID, companions: companions, originalBundleID: originalBundleID, signedBundleID: signedBundleID)
			}
			profiles[newID] = try await dev.downloadProfile(teamID: teamID, appIDID: appID.appIDID)
			NormalSignPlan.shared.extensionProfiles[newID] = profiles[newID]
		}
	}

	/// Best-effort. A free team, or a paid team Apple refuses, simply gets a profile without these
	/// entitlements, and signing drops them so the install is not rejected.
	private func registerSharedContainers(
		dev: DeveloperServicesClient,
		teamID: String,
		appIDID: String,
		companions: [String: [String: Any]],
		originalBundleID: String,
		signedBundleID: String
	) async {
		var groups: [String] = []
		var containers: [String] = []
		for (bundleID, entitlements) in companions {
			let signedID = bundleID == originalBundleID ? signedBundleID : bundleID.replacingOccurrences(of: originalBundleID, with: signedBundleID)
			let force = signedID != bundleID || ResignEntitlements.foreignTeam(entitlements, teamID: teamID)
			groups.append(contentsOf: ResignEntitlements.registerableIdentifiers(ResignEntitlements.strings(entitlements["com.apple.security.application-groups"]), originalBundleID: bundleID, signedBundleID: signedID, teamID: teamID, forceUnique: force))
			for key in ["com.apple.developer.icloud-container-identifiers", "com.apple.developer.ubiquity-container-identifiers"] {
				containers.append(contentsOf: ResignEntitlements.registerableIdentifiers(ResignEntitlements.strings(entitlements[key]), originalBundleID: bundleID, signedBundleID: signedID, teamID: teamID, forceUnique: force))
			}
		}
		if !groups.isEmpty {
			do {
				let portalIDs = try await dev.ensureApplicationGroups(teamID: teamID, identifiers: groups)
				if !portalIDs.isEmpty {
					try await dev.enableAppGroups(teamID: teamID, appIDID: appIDID)
					try await dev.assignApplicationGroups(teamID: teamID, appIDID: appIDID, portalIDs: portalIDs)
				}
			} catch {
				Logger.signing.error("App groups were not added to the profile: \(error.localizedDescription, privacy: .public)")
			}
		}
		if !containers.isEmpty {
			do {
				let portalIDs = try await dev.ensureCloudContainers(teamID: teamID, identifiers: containers)
				if !portalIDs.isEmpty {
					try await dev.enableICloud(teamID: teamID, appIDID: appIDID)
					try await dev.assignCloudContainers(teamID: teamID, appIDID: appIDID, portalIDs: portalIDs)
				}
			} catch {
				Logger.signing.error("iCloud containers were not added to the profile: \(error.localizedDescription, privacy: .public)")
			}
		}
	}
}
