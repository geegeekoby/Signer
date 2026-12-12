//
//  ExportP12View.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  "Export as .p12": asks for a password and shares a real, password-protected PKCS#12
//  plus the matching provisioning profile. The password is never stored or logged.
//

import SwiftUI
import NimbleExtensions
import NimbleViews

struct ExportP12View: View {
	@Environment(\.dismiss) private var dismiss
	let cert: CertificatePair

	@State private var _password = ""
	@State private var _confirm = ""
	@State private var _working = false
	@State private var _errorText: String?

	private var _problem: String? {
		if _password.isEmpty { return nil }
		if _password != _confirm && !_confirm.isEmpty { return .localized("The passwords don't match.") }
		return nil
	}

	private var _canExport: Bool {
		!_password.isEmpty && _password == _confirm && !_working
	}

	var body: some View {
		NBNavigationView(.localized("Export as .p12"), displayMode: .inline) {
			Form {
				Section {
					LabeledContent(.localized("Certificate"), value: cert.nickname ?? .localized("Certificate"))
					SecureField(.localized("Password"), text: $_password)
						.textContentType(.newPassword)
					SecureField(.localized("Confirm password"), text: $_confirm)
						.textContentType(.newPassword)
				} footer: {
					Text(.localized("You'll need this password to use the .p12 in other apps or signers. Assign doesn't save it, so keep it somewhere safe."))
				}
				if let _problem {
					Section { Text(_problem).font(.footnote).foregroundStyle(AssignTheme.warning) }
				}
				if let _errorText {
					Section(.localized("Couldn't export")) { Text(_errorText).font(.footnote).textSelection(.enabled) }
				}
				Section {
					Button {
						_export()
					} label: {
						Label(.localized("Export and share"), systemImage: "square.and.arrow.up")
					}
					.disabled(!_canExport)
				} footer: {
					Text(.localized("Assign shares the .p12 and its matching .mobileprovision together."))
				}
			}
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(.localized("Cancel")) { dismiss() }
				}
			}
		}
	}

	private func _export() {
		_working = true
		_errorText = nil
		let password = _password
		let keyURL = Storage.shared.getFile(.certificate, from: cert)
		let provisionURL = Storage.shared.getFile(.provision, from: cert)
		let name = cert.nickname ?? "Assign"
		Task.detached {
			var message: String?
			var items: [URL] = []
			do {
				guard let keyURL, let provisionURL else { throw AppleIDError.parse("certificate files") }
				let keyData = try Data(contentsOf: keyURL)
				let provisionData = try Data(contentsOf: provisionURL)
				var error: NSError?
				guard let p12 = AssignCreatePKCS12(keyData, provisionData, password, name, &error) else {
					throw error ?? AppleIDError.parse("p12")
				}
				let safe = name.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ")).inverted).joined()
				let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AssignExport_\(UUID().uuidString)", isDirectory: true)
				try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
				let base = safe.trimmingCharacters(in: .whitespaces).isEmpty ? "Assign" : safe
				let p12URL = dir.appendingPathComponent(base + ".p12")
				let provURL = dir.appendingPathComponent(base + ".mobileprovision")
				try p12.write(to: p12URL, options: .completeFileProtection)
				try provisionData.write(to: provURL, options: .completeFileProtection)
				items = [p12URL, provURL]
			} catch {
				message = error.localizedDescription
			}
			let result = items
			let failure = message
			await MainActor.run {
				_working = false
				_password = ""
				_confirm = ""
				if let failure {
					_errorText = failure
				} else {
					// Show the share sheet on top of this sheet, and close this sheet only once sharing is done.
					AssignShareSheet.present(result) { dismiss() }
				}
			}
		}
	}
}
