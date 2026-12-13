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
				
				NBSection(.localized("Signing")) {
					NavigationLink(destination: CertificatesView()) {
						_label(.localized("Certificates"), "person.text.rectangle.fill")
					}
					NavigationLink(destination: AppleIDView()) {
						_label(.localized("Apple ID"), "person.crop.circle.fill")
					}
					NavigationLink(destination: ConfigurationView()) {
						_label(.localized("Signing Defaults"), "signature")
					}
				}
				
				NBSection(.localized("Installing")) {
					NavigationLink(destination: InstallationView()) {
						_label(.localized("Installation"), "arrow.down.app.fill")
					}
					NavigationLink(destination: DirectInstallSetupView()) {
						_label(.localized("On-device install"), "iphone.and.arrow.forward")
					}
					NavigationLink(destination: SignForDeviceView()) {
						_label(.localized("Sign for another device"), "iphone.gen3.radiowaves.left.and.right")
					}
				}
				
				NBSection(.localized("Apps & Protection")) {
					NavigationLink(destination: AssignAppsView()) {
						_label(.localized("Assign Apps"), "square.stack.3d.up.fill")
					}
					NavigationLink(destination: ShieldView()) {
						_label(.localized("Assign Shield"), "checkmark.shield.fill", tint: AssignTheme.info)
					}
				} footer: {
					Text(.localized("Shield is a DNS profile that helps stop Apple revoking signed apps."))
				}
				
				NBSection(.localized("Look & Feel")) {
					NavigationLink(destination: AppearanceView()) {
						_label(.localized("Appearance"), "paintpalette.fill", tint: Color.purple)
					}
					NavigationLink(destination: AppIconView(currentIcon: $_currentIcon)) {
						_label(.localized("App Icon"), "app.badge.fill", tint: Color.purple)
					}
				}
				
				NBSection(.localized("Storage")) {
					NavigationLink(destination: ArchiveView()) {
						_label(.localized("Archive & Compression"), "archivebox.fill", tint: Color.gray)
					}
					Button { UIApplication.open(URL.documentsDirectory.toSharedDocumentsURL()!) } label: {
						_label(.localized("Open Documents"), "folder.fill", tint: Color.gray, external: true)
					}
					Button { UIApplication.open(FileManager.default.archives.toSharedDocumentsURL()!) } label: {
						_label(.localized("Open Archives"), "archivebox.circle.fill", tint: Color.gray, external: true)
					}
					Button { UIApplication.open(FileManager.default.certificates.toSharedDocumentsURL()!) } label: {
						_label(.localized("Open Certificates"), "lock.doc.fill", tint: Color.gray, external: true)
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
	
	private func _label(_ title: String, _ icon: String, tint: Color = AssignTheme.accent, external: Bool = false) -> some View {
		HStack(spacing: AssignTheme.Space.m) {
			AssignIconTile(systemImage: icon, tint: tint, size: 29)
			Text(title).foregroundStyle(.primary)
			if external {
				Spacer(minLength: 0)
				Image(systemName: "arrow.up.forward")
					.font(.footnote.weight(.semibold))
					.foregroundStyle(.tertiary)
					.accessibilityHidden(true)
			}
		}
		.accessibilityElement(children: .combine)
	}
}
