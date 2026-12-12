//
//  SettingsView.swift
//  Assign
//
//  Created by samara on 10.04.2025.
//  Reorganised for Assign.
//

import SwiftUI
import NimbleViews
import UIKit
import Darwin
import IDeviceSwift

// MARK: - View
struct SettingsView: View {
	@Environment(\.dismiss) private var dismiss
	@State private var _currentIcon: String? = UIApplication.shared.alternateIconName
	
	// MARK: Body
	var body: some View {
		NBNavigationView(.localized("Settings")) {
			Form {
				_header()
				
				NBSection(.localized("Identity")) {
					NavigationLink(destination: CertificatesView()) {
						_label(.localized("Certificates"), "person.text.rectangle.fill")
					}
					NavigationLink(destination: AppleIDView()) {
						_label(.localized("Apple ID"), "person.crop.circle.fill")
					}
					NavigationLink(destination: AssignAppsView()) {
						_label(.localized("Assign Apps"), "square.stack.3d.up.fill")
					}
				} footer: {
					Text(.localized("Certificates you own, Apple ID signing, and apps that run inside Assign."))
				}
				
				NBSection(.localized("Protection")) {
					NavigationLink(destination: ShieldView()) {
						_label(.localized("Assign Shield"), "checkmark.shield.fill")
					}
				} footer: {
					Text(.localized("A DNS profile that stops Apple revoking your signed apps."))
				}
				
				NBSection(.localized("Signing & Install")) {
					NavigationLink(destination: ConfigurationView()) {
						_label(.localized("Signing Defaults"), "signature")
					}
					NavigationLink(destination: InstallationView()) {
						_label(.localized("Installation"), "arrow.down.app.fill")
					}
					NavigationLink(destination: DirectInstallSetupView()) {
						_label(.localized("On-device install"), "iphone.and.arrow.forward")
					}
					NavigationLink(destination: SignForDeviceView()) {
						_label(.localized("Sign for another device"), "iphone.gen3.radiowaves.left.and.right")
					}
					NavigationLink(destination: ArchiveView()) {
						_label(.localized("Archive & Compression"), "archivebox.fill")
					}
				} footer: {
					Text(.localized("Default signing options, how apps get installed, and zip compression."))
				}
				
				NBSection(.localized("Look & Feel")) {
					NavigationLink(destination: AppearanceView()) {
						_label(.localized("Appearance"), "paintpalette.fill")
					}
					NavigationLink(destination: AppIconView(currentIcon: $_currentIcon)) {
						_label(.localized("App Icon"), "app.badge.fill")
					}
				}
				
				NBSection(.localized("Files")) {
					Button { UIApplication.open(URL.documentsDirectory.toSharedDocumentsURL()!) } label: {
						_label(.localized("Open Documents"), "folder.fill")
					}
					Button { UIApplication.open(FileManager.default.archives.toSharedDocumentsURL()!) } label: {
						_label(.localized("Open Archives"), "archivebox.circle.fill")
					}
					Button { UIApplication.open(FileManager.default.certificates.toSharedDocumentsURL()!) } label: {
						_label(.localized("Open Certificates"), "lock.doc.fill")
					}
				}
				
				NBSection(.localized("About")) {
					NavigationLink(destination: AboutView()) {
						_label(.localized("About Assign"), "info.circle.fill")
					}
					NavigationLink(destination: AcknowledgementsView()) {
						_label(.localized("Acknowledgements"), "doc.text.fill")
					}
				}
				
				Section {
					NavigationLink(destination: ResetView()) {
						_label(.localized("Reset"), "trash.fill", tint: AssignTheme.danger)
					}
				} footer: {
					Text(.localized("Clear sources, certificates, apps and caches."))
				}
			}
		}
	}
}

// MARK: - View extension
extension SettingsView {
	@ViewBuilder
	private func _header() -> some View {
		Section {
			HStack(spacing: 14) {
				FRAppIconView(size: 56)
				VStack(alignment: .leading, spacing: 2) {
					Text(verbatim: "Assign")
						.font(.system(.title3, design: .rounded).weight(.bold))
					Text(verbatim: "Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")")
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
			}
			.padding(.vertical, 4)
		}
	}
	
	private func _label(_ title: String, _ icon: String, tint: Color = AssignTheme.accent) -> some View {
		Label {
			Text(title).foregroundStyle(.primary)
		} icon: {
			Image(systemName: icon)
				.font(.system(size: 13, weight: .semibold))
				.foregroundStyle(.white)
				.frame(width: 28, height: 28)
				.background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint))
		}
	}
}
