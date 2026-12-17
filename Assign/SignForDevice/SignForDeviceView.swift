//
//  SignForDeviceView.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  "Sign for another device": pick an IPA, pick or enter the target iPhone, sign, export.
//

import SwiftUI
import CoreData
import NimbleExtensions
import NimbleViews

/// Wraps the screen in its own navigation stack when it is shown as a sheet.
struct SignForDeviceSheet: View {
	@Environment(\.dismiss) private var dismiss
	let app: AppInfoPresentable
	var freeAccountCompatibility: Bool? = nil

	var body: some View {
		NavigationView {
			SignForDeviceView(app: app, freeAccountCompatibility: freeAccountCompatibility)
				.toolbar {
					ToolbarItem(placement: .cancellationAction) { Button(String.localized("Close")) { dismiss() } }
				}
		}
	}
}

struct SignForDeviceView: View {
	@ObservedObject private var _appleID = AppleIDManager.shared
	@StateObject private var _downloadManager = DownloadManager.shared

	@FetchRequest(
		entity: Imported.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \Imported.date, ascending: false)],
		animation: .snappy
	) private var _imported: FetchedResults<Imported>

	@State private var _selected: AnyApp?
	@State private var _isImporting = false
	@State private var _devices: [DevDevice] = []
	@State private var _loadingDevices = false
	@State private var _deviceError: String?
	@State private var _chosenUDID: String?
	@State private var _enterManually = false
	@State private var _name = ""
	@State private var _udid = ""
	@State private var _working = false
	@State private var _errorText: String?
	@State private var _exported: URL?
	@State private var _removed: AssignCompat.Report?
	@State private var _compat: Bool
	@State private var _knownImportedCount = 0
	/// This iPhone's own UDID, as resolved on this screen (installer, pairing or manual).
	@State private var _thisDeviceUDID: String? = DeviceUDID.resolve()?.udid

	init(app: AppInfoPresentable? = nil, freeAccountCompatibility: Bool? = nil) {
		_selected = app.map { AnyApp(base: $0) }
		let fallback = AppleIDManager.shared.teamIsFree != false
		__compat = State(initialValue: freeAccountCompatibility ?? fallback)
	}

	private var _targetUDID: String? {
		if _enterManually { return DeviceUDID.normalised(_udid) }
		return _chosenUDID
	}

	private var _thisDeviceName: String {
		DeviceUDID.installerDeviceName ?? "iPhone"
	}

	/// Team devices other than this iPhone (this one gets its own "This device" row).
	private var _otherDevices: [DevDevice] {
		_devices.filter { $0.udid.uppercased() != _thisDeviceUDID?.uppercased() }
	}

	private var _targetName: String {
		if _enterManually {
			let n = _name.trimmingCharacters(in: .whitespacesAndNewlines)
			return n.isEmpty ? "iPhone" : n
		}
		if let mine = _thisDeviceUDID, _chosenUDID?.uppercased() == mine.uppercased() {
			return _devices.first(where: { $0.udid.uppercased() == mine.uppercased() })?.name ?? _thisDeviceName
		}
		return _devices.first(where: { $0.udid == _chosenUDID })?.name ?? "iPhone"
	}

	private var _udidLooksWrong: Bool {
		_enterManually && !_udid.trimmingCharacters(in: .whitespaces).isEmpty && DeviceUDID.normalised(_udid) == nil
	}

	private var _canSign: Bool {
		_selected != nil && _targetUDID != nil && _appleID.signedInAppleID != nil && !_working
	}

	var body: some View {
		Form {
			Section {
				Label {
					Text(String.localized("Assign signs the IPA here, over the internet only, then hands you the file. It doesn't install anything. iOS won't install an IPA from AirDrop or Files, so the other iPhone still needs a computer installer or another signer to put it on."))
						.font(.footnote)
				} icon: {
					Image(systemName: "info.circle.fill").foregroundStyle(AssignTheme.accent)
				}
			}

			if _appleID.signedInAppleID == nil {
				Section {
					NavigationLink(destination: AppleIDView()) {
						Label(String.localized("Sign in with Apple ID"), systemImage: "person.crop.circle")
					}
				} footer: {
					Text(String.localized("Signing uses your free Apple ID's development certificate."))
				}
			}

			_appSection()
			_deviceSection()

			if let status = _appleID.status {
				Section { HStack { ProgressView(); Text(status) } }
			}
			if let _errorText {
				Section(String.localized("Couldn't sign")) {
					Text(_errorText).font(.footnote).textSelection(.enabled)
				}
			}
			if let _exported {
				Section {
					Label(_exported.lastPathComponent, systemImage: "checkmark.seal.fill")
						.foregroundStyle(AssignTheme.accent)
					Button {
						AssignShareSheet.present([_exported])
					} label: {
						Label(String.localized("Share or save to Files"), systemImage: "square.and.arrow.up")
					}
					if let _removed, !_removed.names.isEmpty {
						Text(_removed.names.joined(separator: ", "))
							.font(.subheadline)
						Text(_removed.message)
							.font(.footnote)
							.foregroundStyle(.secondary)
					}
				} header: {
					Text(String.localized("Signed"))
				} footer: {
					Text(String.localized("Also saved in Settings › Open Archives. The app stops opening after 7 days, like any free Apple ID install."))
				}
			}

			Section {
				Toggle(String.localized("Free account compatibility"), isOn: $_compat)
			} footer: {
				Text(String.localized("On for a free Apple ID. Assign adds a small helper when Siri, App Groups, Push or iCloud have to be removed, so those calls don't crash the app."))
			}

			Section {
				Button { _sign() } label: {
					Label(String.localized("Sign and export IPA"), systemImage: "signature")
				}
				.disabled(!_canSign)
			} footer: {
				Text(String.localized("Apps signed with a free Apple ID drop their extensions and last 7 days. Free accounts can register only a few devices, and Apple doesn't let you remove one."))
			}
		}
		.navigationTitle(String.localized("Sign for another device"))
		.navigationBarTitleDisplayMode(.inline)
		.sheet(isPresented: $_isImporting) {
			FileImporterRepresentableView(
				allowedContentTypes: [.ipa, .tipa],
				allowsMultipleSelection: false,
				onDocumentsPicked: { urls in
					_knownImportedCount = _imported.count
					for url in urls {
						let id = "AssignManualDownload_\(UUID().uuidString)"
						let dl = _downloadManager.startArchive(from: url, id: id)
						try? _downloadManager.handlePachageFile(url: url, dl: dl)
					}
				}
			)
			.ignoresSafeArea()
		}
		.onChange(of: _imported.count) { count in
			// A freshly imported IPA becomes the chosen one.
			if count > _knownImportedCount, let latest = _imported.first {
				_selected = AnyApp(base: latest)
			}
			_knownImportedCount = count
		}
		.task {
			_knownImportedCount = _imported.count
			_thisDeviceUDID = DeviceUDID.resolve()?.udid
			// Default to this iPhone; the user can pick another registered device or enter another UDID.
			if _chosenUDID == nil, !_enterManually, let mine = _thisDeviceUDID { _chosenUDID = mine }
			await _loadDevices()
		}
	}

	// MARK: Sections
	@ViewBuilder
	private func _appSection() -> some View {
		Section {
			if let app = _selected?.base {
				HStack(spacing: 12) {
					FRAppIconView(app: app, size: 40)
					VStack(alignment: .leading, spacing: 2) {
						Text(app.name ?? String.localized("Unknown")).font(.system(.body, design: .rounded).weight(.semibold))
						Text([app.version, app.identifier].compactMap { $0 }.joined(separator: " · "))
							.font(.caption).foregroundStyle(.secondary).lineLimit(1)
					}
				}
			}
			Button { _isImporting = true } label: {
				Label(String.localized("Choose an IPA from Files"), systemImage: "folder")
			}
			if !_imported.isEmpty {
				Menu {
					ForEach(_imported.prefix(30), id: \.objectID) { app in
						Button(app.name ?? String.localized("Unknown")) { _selected = AnyApp(base: app) }
					}
				} label: {
					Label(String.localized("Pick from your Library"), systemImage: "square.stack")
				}
			}
		} header: {
			Text(String.localized("1. The app"))
		}
	}

	@ViewBuilder
	private func _deviceSection() -> some View {
		Section {
			if _appleID.signedInAppleID != nil {
				if _loadingDevices {
					HStack { ProgressView(); Text(String.localized("Fetching devices on your team…")).font(.footnote) }
				}
				if let mine = _thisDeviceUDID {
					Button {
						_enterManually = false
						_chosenUDID = mine
					} label: {
						HStack {
							VStack(alignment: .leading, spacing: 2) {
								Text(String.localized("This device (%@)", arguments: _devices.first(where: { $0.udid.uppercased() == mine.uppercased() })?.name ?? _thisDeviceName)).foregroundStyle(.primary)
								Text(mine).font(.caption2.monospaced()).foregroundStyle(.secondary)
							}
							Spacer()
							if !_enterManually && _chosenUDID?.uppercased() == mine.uppercased() {
								Image(systemName: "checkmark.circle.fill").foregroundStyle(AssignTheme.accent)
							}
						}
					}
				}
				ForEach(_otherDevices) { device in
					Button {
						_enterManually = false
						_chosenUDID = device.udid
					} label: {
						HStack {
							VStack(alignment: .leading, spacing: 2) {
								Text(device.name).foregroundStyle(.primary)
								Text(device.udid).font(.caption2.monospaced()).foregroundStyle(.secondary)
							}
							Spacer()
							if !_enterManually && _chosenUDID == device.udid {
								Image(systemName: "checkmark.circle.fill").foregroundStyle(AssignTheme.accent)
							}
						}
					}
				}
				if let _deviceError {
					Text(_deviceError).font(.footnote).foregroundStyle(.secondary)
				}
			}
			Toggle(String.localized("Add a new device by UDID"), isOn: $_enterManually)
				.tint(AssignTheme.accent)
			if _enterManually {
				TextField(String.localized("Name, e.g. Kobe's iPhone 15"), text: $_name)
				TextField("00008120-000C08382EB8201E", text: $_udid)
					.textInputAutocapitalization(.characters)
					.autocorrectionDisabled()
					.font(.body.monospaced())
				if _udidLooksWrong {
					Label(String.localized("That doesn't look like a UDID. It's 8 characters, a dash, then 16 more (or 40 characters on older iPhones)."), systemImage: "exclamationmark.triangle.fill")
						.font(.footnote)
						.foregroundStyle(AssignTheme.warning)
				}
			}
		} header: {
			Text(String.localized("2. The iPhone"))
		} footer: {
			Text(String.localized("Find a UDID in Finder, 3uTools or udid.tech. Assign adds it to your Apple ID team so the profile covers that iPhone."))
		}
	}

	// MARK: Actions
	private func _loadDevices() async {
		guard _appleID.signedInAppleID != nil else { return }
		_loadingDevices = true
		_deviceError = nil
		_appleID.unattended = true
		defer { _loadingDevices = false; _appleID.unattended = false }
		do {
			_devices = try await _appleID.registeredDevices()
			if _devices.isEmpty && _thisDeviceUDID == nil { _deviceError = String.localized("No devices are registered on your team yet. Add one by UDID.") }
		} catch {
			_deviceError = String.localized("Couldn't fetch your team's devices. You can still add one by UDID. (%@)", arguments: error.localizedDescription)
		}
	}

	private func _sign() {
		guard let app = _selected?.base, let udid = _targetUDID else { return }
		let name = _targetName
		_working = true
		_errorText = nil
		_exported = nil
		_removed = nil
		AssignCompat.latest = nil
		let compat = _compat
		Task { @MainActor in
			do {
				let url = try await _appleID.signForDevice(app, target: (name: name, udid: udid), freeAccountCompatibility: compat)
				_exported = url
				_removed = AssignCompat.latest
				AssignShareSheet.present([url])
				await _loadDevices()
			} catch {
				_appleID.status = nil
				_errorText = error.localizedDescription
			}
			_working = false
		}
	}
}
