//
//  AboutView.swift
//  Signer
//
//  Created by samara on 30.04.2025.
//  Rewritten for Signer.
//

import SwiftUI
import NimbleViews

// MARK: - View
struct AboutView: View {
	var body: some View {
		NBList(.localized("About")) {
			Section {
				VStack(spacing: 10) {
					FRAppIconView(size: 88)
					Text(verbatim: "Signer")
						.font(.system(.title, design: .rounded).weight(.bold))
					Text(verbatim: "Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")")
						.font(.subheadline)
						.foregroundStyle(.secondary)
					Text(.localized("Sign, tweak and install apps right on your device."))
						.font(.footnote)
						.foregroundStyle(.secondary)
						.multilineTextAlignment(.center)
				}
				.frame(maxWidth: .infinity)
				.padding(.vertical, 12)
			}
			
			Section {
				LabeledContent(String.localized("Bundle ID"), value: Bundle.main.bundleIdentifier ?? "")
				LabeledContent(String.localized("Licence"), value: "GPL-3.0")
				NavigationLink(destination: AcknowledgementsView()) {
					Label(.localized("Acknowledgements"), systemImage: "doc.text")
				}
			} footer: {
				Text(.localized("Signer is free software under the GNU GPL v3 and builds on open-source projects listed in Acknowledgements."))
			}
		}
	}
}
