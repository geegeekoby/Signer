//
//  IdentityView.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//

import SwiftUI
import CoreData
import NimbleViews

/// One place for everything that signs: certificates, Apple ID and Assign Apps.
struct IdentityView: View {
	@AppStorage("Assign.selectedCert") private var _storedSelectedCert: Int = 0
	@ObservedObject private var _appleID = AppleIDManager.shared
	@ObservedObject private var _hosted = AssignAppsManager.shared

	@FetchRequest(
		entity: CertificatePair.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)],
		animation: .snappy
	) private var _certificates: FetchedResults<CertificatePair>

	private var _selectedCertificate: CertificatePair? {
		guard _storedSelectedCert >= 0, _storedSelectedCert < _certificates.count else { return nil }
		return _certificates[_storedSelectedCert]
	}

	var body: some View {
		NavigationStack {
			List {
				Section {
					if let cert = _selectedCertificate {
						NavigationLink {
							CertificatesView()
						} label: {
							_activeCertificate(cert)
						}
					} else {
						AssignEmptyState(
							systemImage: "person.text.rectangle",
							title: .localized("No certificate"),
							message: .localized("Import a .p12 and .mobileprovision you own, or sign in with an Apple ID.")
						) {
							HStack(spacing: AssignTheme.Space.s) {
								NavigationLink {
									CertificatesView()
								} label: {
									Text(String.localized("Add Certificate"))
								}
								.buttonStyle(AssignPillButtonStyle())
								NavigationLink {
									AppleIDView()
								} label: {
									Text(String.localized("Use Apple ID"))
								}
								.buttonStyle(AssignPillButtonStyle(prominent: false))
							}
						}
						.listRowBackground(Color.clear)
					}
				} header: {
					Text(.localized("Active certificate"))
				}

				Section {
					NavigationLink {
						CertificatesView()
					} label: {
						_row(.localized("Certificates"), subtitle: .localized("%lld installed", arguments: _certificates.count), systemImage: "person.text.rectangle.fill")
					}
					NavigationLink {
						AppleIDView()
					} label: {
						_row(
							.localized("Apple ID"),
							subtitle: _appleID.signedInAppleID ?? String.localized("Not signed in"),
							systemImage: "person.crop.circle.fill",
							badge: _appleID.signedInAppleID == nil ? nil : (String.localized("On"), AssignTone.success)
						)
					}
					if _appleID.signedInAppleID != nil {
						AssignUsageView()
							.padding(.vertical, AssignTheme.Space.xxs)
					}
					NavigationLink {
						AssignAppsView()
					} label: {
						_row(.localized("Assign Apps"), subtitle: .localized("%lld apps running inside Assign", arguments: _hosted.apps.count), systemImage: "square.stack.3d.up.fill")
					}
				} header: {
					HStack {
						Text(.localized("Manage"))
						Spacer()
						AssignInfoButton(
							title: .localized("Identity"),
							message: .localized("Certificates sign apps for install. Apple ID creates a development certificate for this device. Assign Apps run inside Assign, so they don't count toward the free account's app limit.")
						)
						.textCase(nil)
					}
				}
			}
			.assignTabBarClearance()
			.assignDropImport(AssignDrop.certificateTypes)
			.navigationTitle(.localized("Identity"))
		}
	}

	private func _activeCertificate(_ cert: CertificatePair) -> some View {
		let decoded = Storage.shared.getProvisionFileDecoded(for: cert)
		let days = AssignExpiry.daysLeft(cert.expiration)
		let revoked = cert.revoked
		return HStack(spacing: AssignTheme.Space.m) {
			AssignIconTile(systemImage: AssignExpiry.icon(days: days, revoked: revoked), tint: AssignExpiry.color(days: days, revoked: revoked), size: 44, filled: false)
			VStack(alignment: .leading, spacing: AssignTheme.Space.xs) {
				Text(cert.nickname ?? decoded?.Name ?? String.localized("Certificate"))
					.font(AssignFont.rowTitle)
					.lineLimit(1)
				if let team = decoded?.TeamName {
					Text(team).font(.caption).foregroundStyle(.secondary).lineLimit(1)
				}
				AssignBadge(text: AssignExpiry.label(days: days, revoked: revoked), tone: AssignExpiry.tone(days: days, revoked: revoked))
			}
		}
		.padding(.vertical, AssignTheme.Space.xs)
		.accessibilityElement(children: .combine)
	}

	private func _row(_ title: String, subtitle: String, systemImage: String, badge: (String, AssignTone)? = nil) -> some View {
		HStack(spacing: AssignTheme.Space.m) {
			AssignIconTile(systemImage: systemImage)
			VStack(alignment: .leading, spacing: AssignTheme.Space.xxs) {
				Text(title).font(AssignFont.rowTitle)
				Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
			}
			Spacer(minLength: 0)
			if let badge {
				AssignBadge(text: badge.0, tone: badge.1)
			}
		}
		.padding(.vertical, AssignTheme.Space.xxs)
		.accessibilityElement(children: .combine)
	}
}
