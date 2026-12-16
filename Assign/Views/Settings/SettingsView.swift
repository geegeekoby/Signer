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
	@ObservedObject private var _setup = FirstLaunchSetup.shared
	@State private var _showSetup = false
	
	// MARK: Body
	var body: some View {
		NBNavigationView(.localized("Settings")) {
			Form {
				_header()
				
				NBSection(.localized("Setup")) {
					Button {
						AssignHaptics.tap()
						_setup.onlySteps = nil
						_showSetup = true
					} label: {
						_label(.localized("Setup checklist"), "checklist", tint: AssignTheme.success)
					}
				}

				// Each feature's settings live together.
				NBSection(.localized("Apple ID & Signing")) {
					NavigationLink(destination: AppleIDView()) {
						_label(.localized("Apple ID & App IDs"), "person.crop.circle.fill")
					}
					NavigationLink(destination: CertificatesView()) {
						_label(.localized("Certificates"), "person.text.rectangle.fill")
					}
					NavigationLink(destination: ConfigurationView()) {
						_label(.localized("Signing Defaults"), "signature")
					}
				}
				
				NBSection(.localized("Installing on this iPhone")) {
					NavigationLink(destination: DirectInstallSetupView()) {
						_label(.localized("Install Setup & Refresh"), "iphone.and.arrow.forward")
					}
					NavigationLink(destination: InstallationView()) {
						_label(.localized("Pairing & VPN"), "network")
					}
					NavigationLink(destination: ShieldView()) {
						_label(.localized("Assign Shield"), "checkmark.shield.fill", tint: AssignTheme.info)
					}
				}

				NBSection(.localized("Notifications")) {
					NavigationLink(destination: NotificationsView()) {
						_label(.localized("Notifications & Assign Web"), "bell.badge.fill")
					}
				}

				NBSection(.localized("Run in Assign")) {
					NavigationLink(destination: AssignAppsView()) {
						_label(.localized("Assign Apps"), "play.rectangle.fill")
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
				
				NBSection(.localized("About")) {
					UpdateCheckRow()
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
			.sheet(isPresented: $_showSetup) { FirstLaunchSetupView() }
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
