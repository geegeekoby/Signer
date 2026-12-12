//
//  InstallationView.swift
//  Assign
//
//  Created by samara on 3.06.2025.
//

import SwiftUI
import NimbleViews

// MARK: - View
struct InstallationView: View {
	@AppStorage("Assign.installationMethod") private var _installationMethod: Int = 1
	@State private var _showMethodChangedAlert = false

	private let _installationMethods: [String] = [
		.localized("Server"),
		.localized("idevice")
	]
	
	// MARK: Body
	var body: some View {
		NBList(.localized("Installation")) {
			Section {
				Picker(.localized("Installation Type"), systemImage: "arrow.down.app", selection: $_installationMethod) {
					ForEach(_installationMethods.indices, id: \.description) { index in
						Text(_installationMethods[index]).tag(index)
					}
				}
			} footer: {
				Text(.localized("idevice (default):\nUses the loopback VPN and a pairing file. Uploads the app over AFC and asks installd to install it, like a computer does.\n\nServer:\nUses a local web server and itms-services://. On iOS 27 this doesn't work for apps signed with a free Apple ID, so use idevice."))
			}
			
			if _installationMethod == 0 {
				ServerView()
			} else if _installationMethod == 1 {
				TunnelView()
			}
		}
		.onChange(of: _installationMethod) { newValue in
			guard newValue == 0 else { return }
			_showMethodChangedAlert = true
		}
		.alert(.localized("Server installs"), isPresented: $_showMethodChangedAlert) {
			Button(.localized("Use idevice"), role: .cancel) {
				_installationMethod = 1
			}
			Button(.localized("Keep Server"), role: .destructive) {}
		} message: {
			Text(.localized("Server installs don't work on iOS 27 for apps signed with a free Apple ID. iOS just won't start them, and the install stays at Ready."))
		}


		.animation(.default, value: _installationMethod)
	}
}

