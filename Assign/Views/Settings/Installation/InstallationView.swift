//
//  InstallationView.swift
//  Assign
//
//  Created by samara on 3.06.2025.
//

import SwiftUI
import NimbleViews

// MARK: - View
/// On-device (idevice) install: the loopback WireGuard "Assign" tunnel plus a pairing file.
/// The old Server (itms-services) type isn't offered: on iOS 27 it can't start apps signed with a free Apple ID.
struct InstallationView: View {
	@AppStorage("Assign.installationMethod") private var _installationMethod: Int = 1

	// MARK: Body
	var body: some View {
		NBList(.localized("Pairing & VPN")) {
			Section {
				Label(String.localized("Installs go straight to iOS's installer through Assign's loopback VPN and this iPhone's pairing file, like a computer does."), systemImage: "iphone.and.arrow.forward")
					.font(.footnote)
			}
			TunnelView()
		}
		.onAppear { if _installationMethod != 1 { _installationMethod = 1 } }
	}
}
