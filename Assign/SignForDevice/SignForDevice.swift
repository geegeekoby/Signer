//
//  SignForDevice.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Sign-only: signs an IPA for another iPhone's UDID with the free Apple ID and exports it.
//  Needs the internet only. It never touches the VPN, lockdown, pairing or install code.
//

import Foundation
import CoreData
import UIKit
import NimbleExtensions
import IDeviceSwift

extension AppleIDManager {
	/// Registers the target device on the team, refreshes the App ID and profile so they include it,
	/// signs the app with the team's development certificate and packs a signed IPA into Archives.
	func signForDevice(_ app: AppInfoPresentable, target: (name: String, udid: String), freeAccountCompatibility: Bool? = nil) async throws -> URL {
		guard let original = app.identifier else { throw AppleIDError.parse("bundle identifier") }
		// If Apple asks for a code part-way through, fail with a clear message rather than waiting for one.
		unattended = true
		defer { unattended = false }
		let kept = NormalSignPlan.shared.normalKept(bundleId: original)
		let companions = BundleEntitlements.companions(app: app, kept: kept)
		let identity = try await prepareIdentity(originalBundleID: original, appName: app.name ?? "App", targetDevice: target, companions: companions)
		var options = OptionsManager.shared.options
		options.appIdentifier = identity.bundleIdentifier
		options.signingOption = .default
		options.freeAccountCompatibility = freeAccountCompatibility ?? identity.isFreeTeam
		options.post_installAppAfterSigned = false
		let normal = applyExtensionChoice(bundleId: original, app: app, isFreeTeam: identity.isFreeTeam, options: &options)
		if normal, let kept = NormalSignPlan.shared.normalKept(bundleId: original) {
			try await prepareExtensionProfiles(originalBundleID: original, signedBundleID: identity.bundleIdentifier, kept: kept, companions: companions)
		} else if identity.isFreeTeam {
			// Each extension would need its own App ID (free accounts get 10 a week), so drop them.
			options.removeFiles = Array(Set(options.removeFiles + ["PlugIns", "Extensions"]))
		}
		defer { status = nil }
		status = .localized("Signing…")
		try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
			FR.signPackageFile(app, using: options, icon: nil, certificate: identity.certificate) { error in
				if let error { cont.resume(throwing: error) } else { cont.resume() }
			}
		}
		let request = NSFetchRequest<Signed>(entityName: "Signed")
		request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
		let all = (try? Storage.shared.container.viewContext.fetch(request)) ?? []
		guard let signed = all.first(where: { $0.identifier == identity.bundleIdentifier }) ?? all.first else {
			throw AppleIDError.parse("signed copy")
		}
		status = .localized("Packing the signed IPA…")
		let handler = ArchiveHandler(app: signed, viewModel: InstallerStatusViewModel(isIdevice: false))
		try await handler.move()
		let packageURL = try await handler.archive()
		guard let exported = try await handler.moveToArchive(packageURL), FileManager.default.fileExists(atPath: exported.path) else {
			throw AppleIDError.parse("exported IPA")
		}
		return exported
	}
}
