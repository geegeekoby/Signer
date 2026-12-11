//
//  IdentityView.swift
//  Signer
//
//  Part of Signer (GPL-3.0-or-later).
//

import SwiftUI
import CoreData
import NimbleViews

/// One place for everything that signs: certificates, Apple ID and Signer Apps.
struct IdentityView: View {
	@AppStorage("Signer.selectedCert") private var _storedSelectedCert: Int = 0
	@ObservedObject private var _appleID = AppleIDManager.shared
	@ObservedObject private var _hosted = SignerAppsManager.shared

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
							CertificatesCellView(cert: cert)
						}
					} else {
						SignerEmptyState(
							systemImage: "person.text.rectangle",
							title: .localized("No certificate"),
							message: .localized("Import a .p12 and .mobileprovision you own, or sign in with your Apple ID.")
						)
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
						_row(.localized("Apple ID"), subtitle: _appleID.signedInAppleID ?? String.localized("Not signed in"), systemImage: "person.crop.circle.fill")
					}
					NavigationLink {
						SignerAppsView()
					} label: {
						_row(.localized("Signer Apps"), subtitle: .localized("%lld apps running inside Signer", arguments: _hosted.apps.count), systemImage: "square.stack.3d.up.fill")
					}
				} header: {
					Text(.localized("Manage"))
				} footer: {
					Text(.localized("Certificates sign apps for install. Apple ID creates a development certificate for this device. Signer Apps run inside Signer, so they don't count toward the free account's app limit."))
				}
			}
			.navigationTitle(.localized("Identity"))
		}
	}

	private func _row(_ title: String, subtitle: String, systemImage: String) -> some View {
		HStack(spacing: 12) {
			Image(systemName: systemImage)
				.font(.system(size: 16, weight: .semibold))
				.foregroundStyle(.white)
				.frame(width: 32, height: 32)
				.background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(SignerTheme.accentGradient))
			VStack(alignment: .leading, spacing: 2) {
				Text(title).font(.system(.body, design: .rounded).weight(.semibold))
				Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
			}
		}
		.padding(.vertical, 2)
	}
}
