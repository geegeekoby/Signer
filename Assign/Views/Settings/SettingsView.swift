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
					NavigationLink(destination: DirectInstallSetupView()) {
						_label(.localized("On-device install"), "iphone.and.arrow.forward")
					}
					NavigationLink(destination: InstallationView()) {
						_label(.localized("Install Method"), "arrow.down.app.fill")
					}
					NavigationLink(destination: ShieldView()) {
						_label(.localized("Assign Shield"), "checkmark.shield.fill", tint: AssignTheme.info)
					}
				}
				
				NBSection(.localized("General")) {
					NavigationLink(destination: AppearanceView()) {
						_label(.localized("Appearance"), "paintpalette.fill", tint: Color.purple)
					}
					NavigationLink(destination: AppIconView(currentIcon: $_currentIcon)) {
						_label(.localized("App Icon"), "app.badge.fill", tint: Color.purple)
					}
					NavigationLink(destination: _AssignStorageView()) {
						_label(.localized("Files & Storage"), "folder.fill", tint: Color.gray)
					}
				}
				
				NBSection(.localized("Help")) {
					NavigationLink(destination: HealthCheckView()) {
						_label(.localized("Health Check"), "stethoscope", tint: AssignTheme.success)
					}
					NavigationLink(destination: BackupView()) {
						_label(.localized("Backup & Restore"), "externaldrive.fill", tint: AssignTheme.info)
					}
				}
				
				NBSection(.localized("About")) {
					NavigationLink(destination: AboutView()) {
						_label(.localized("About Assign"), "info.circle.fill")
					}
					NavigationLink(destination: AcknowledgementsView()) {
						_label(.localized("Acknowledgements"), "doc.text.fill")
					}
					NavigationLink(destination: ResetView()) {
						_label(.localized("Reset"), "trash.fill", tint: AssignTheme.danger)
					}
				}
			}
		}
	}
}

/// Archive settings and shortcuts to Assign's folders in Files.
private struct _AssignStorageView: View {
	var body: some View {
		Form {
			Section {
				NavigationLink(destination: ArchiveView()) {
					Label(String.localized("Archive & Compression"), systemImage: "archivebox")
				}
			}
			Section {
				Button { UIApplication.open(URL.documentsDirectory.toSharedDocumentsURL()!) } label: {
					Label(String.localized("Documents"), systemImage: "folder")
				}
				Button { UIApplication.open(FileManager.default.archives.toSharedDocumentsURL()!) } label: {
					Label(String.localized("Archives"), systemImage: "archivebox.circle")
				}
				Button { UIApplication.open(FileManager.default.certificates.toSharedDocumentsURL()!) } label: {
					Label(String.localized("Certificates"), systemImage: "lock.doc")
				}
			} header: {
				Text(String.localized("Open in Files"))
			}
		}
		.navigationTitle(String.localized("Files & Storage"))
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
