//
//  AssignDrop.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Drag and drop: a highlighted drop zone that copies dropped files into
//  Assign's temporary folder (with security-scoped access), and dragging
//  library apps out as .ipa files.
//

import SwiftUI
import UniformTypeIdentifiers
import CoreData
import IDeviceSwift

enum AssignDrop {
	static let ipaTypes: [UTType] = [.ipa, .tipa]
	static let certificateTypes: [UTType] = [.p12, .mobileProvision]
	static let tweakTypes: [UTType] = [.dylib, .deb]

	/// Copies each dropped item to a private temporary folder, then hands the copies back on the main queue.
	static func load(_ providers: [NSItemProvider], allowed: [UTType], completion: @escaping ([URL]) -> Void) {
		let group = DispatchGroup()
		let lock = NSLock()
		var urls: [URL] = []
		let extensions = Set(allowed.compactMap { $0.preferredFilenameExtension?.lowercased() })

		func keep(_ source: URL) {
			let scoped = source.startAccessingSecurityScopedResource()
			defer { if scoped { source.stopAccessingSecurityScopedResource() } }
			guard extensions.isEmpty || extensions.contains(source.pathExtension.lowercased()) else { return }
			let folder = FileManager.default.temporaryDirectory
				.appendingPathComponent("AssignDrop", isDirectory: true)
				.appendingPathComponent(UUID().uuidString, isDirectory: true)
			let target = folder.appendingPathComponent(source.lastPathComponent)
			do {
				try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
				try FileManager.default.copyItem(at: source, to: target)
				lock.lock(); urls.append(target); lock.unlock()
			} catch {}
		}

		for provider in providers {
			let match = provider.registeredTypeIdentifiers.first { id in
				guard let type = UTType(id) else { return false }
				return allowed.contains { type.conforms(to: $0) }
			}
			group.enter()
			if let match {
				provider.loadFileRepresentation(forTypeIdentifier: match) { url, _ in
					if let url { keep(url) }
					group.leave()
				}
			} else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
				provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
					if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
						keep(url)
					} else if let url = item as? URL {
						keep(url)
					}
					group.leave()
				}
			} else {
				// Some apps only offer generic data with a file name: try the first registered type.
				if let id = provider.registeredTypeIdentifiers.first {
					provider.loadFileRepresentation(forTypeIdentifier: id) { url, _ in
						if let url { keep(url) }
						group.leave()
					}
				} else {
					group.leave()
				}
			}
		}
		group.notify(queue: .main) {
			if urls.isEmpty { AssignHaptics.error() } else { AssignHaptics.success() }
			completion(urls)
		}
	}

	/// Imports .ipa/.tipa files into the library, the same way the Files picker does.
	static func importApps(_ urls: [URL]) {
		for url in urls {
			let id = "AssignManualDownload_\(UUID().uuidString)"
			let dl = DownloadManager.shared.startArchive(from: url, id: id)
			try? DownloadManager.shared.handlePachageFile(url: url, dl: dl)
		}
	}

	/// Drag a library app out as an .ipa. The archive is only built if the drop target asks for it.
	static func itemProvider(for app: AppInfoPresentable) -> NSItemProvider {
		let provider = NSItemProvider()
		let name = (app.name ?? "App").replacingOccurrences(of: "/", with: "-")
		provider.suggestedName = "\(name).ipa"
		provider.registerFileRepresentation(forTypeIdentifier: UTType.ipa.identifier, fileOptions: [], visibility: .all) { completion in
			let progress = Progress(totalUnitCount: 1)
			Task { @MainActor in
				do {
					let handler = ArchiveHandler(app: app, viewModel: InstallerStatusViewModel(isIdevice: false))
					try await handler.move()
					let url = try await handler.archive()
					progress.completedUnitCount = 1
					completion(url, false, nil)
				} catch {
					completion(nil, false, error)
				}
			}
			return progress
		}
		return provider
	}
}

/// Highlighted drop zone overlay with haptics.
private struct _AssignDropZone: ViewModifier {
	let types: [UTType]
	let title: String
	let systemImage: String
	let perform: ([URL]) -> Void
	@State private var _targeted = false

	func body(content: Content) -> some View {
		content
			.overlay {
				if _targeted {
					ZStack {
						RoundedRectangle(cornerRadius: AssignTheme.Radius.hero, style: .continuous)
							.fill(.ultraThinMaterial)
						RoundedRectangle(cornerRadius: AssignTheme.Radius.hero, style: .continuous)
							.strokeBorder(AssignTheme.accent, style: StrokeStyle(lineWidth: 2.5, dash: [10, 7]))
						VStack(spacing: AssignTheme.Space.m) {
							Image(systemName: systemImage)
								.font(.system(size: 44, weight: .semibold))
								.foregroundStyle(AssignTheme.accent)
							Text(title)
								.font(AssignFont.label)
								.multilineTextAlignment(.center)
						}
						.padding()
					}
					.padding(AssignTheme.Space.m)
					.allowsHitTesting(false)
					.transition(.opacity.combined(with: .scale(scale: 0.98)))
					.accessibilityHidden(true)
				}
			}
			.animation(AssignTheme.spring, value: _targeted)
			.onDrop(of: types + [.fileURL], isTargeted: $_targeted) { providers in
				AssignDrop.load(providers, allowed: types, completion: perform)
				return true
			}
			.onChange(of: _targeted) { on in
				if on { AssignHaptics.selection() }
			}
	}
}

extension View {
	func assignFileDrop(_ types: [UTType], title: String, systemImage: String, perform: @escaping ([URL]) -> Void) -> some View {
		modifier(_AssignDropZone(types: types, title: title, systemImage: systemImage, perform: perform))
	}
}

/// Dropped certificate files, used to open the add-certificate sheet pre-filled.
struct AssignDroppedCertificate: Identifiable {
	let id = UUID()
	var p12: URL?
	var provision: URL?

	init?(_ urls: [URL]) {
		p12 = urls.first { $0.pathExtension.lowercased() == "p12" }
		provision = urls.first { $0.pathExtension.lowercased() == "mobileprovision" }
		if p12 == nil && provision == nil { return nil }
	}
}

/// What the user wants to do with an app when the signing screen opens.
enum SignIntent: Equatable {
	case install, share, anotherDevice
}

/// Drop target for Home, Library and Identity: IPAs get an options sheet, certificates open the import sheet.
/// With listens set, it also handles files opened from other apps (one instance at the app root).
private struct _AssignDropImport: ViewModifier {
	let types: [UTType]
	var acceptsDrops = true
	var listens = false
	@FetchRequest(
		entity: Imported.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \Imported.date, ascending: false)]
	) private var _imported: FetchedResults<Imported>

	@State private var _droppedApps: [URL] = []
	@State private var _isAskingPresented = false
	@State private var _pendingIntent: SignIntent?
	@State private var _waitingForImport = false
	@State private var _signing: AnyApp?
	@State private var _intent: SignIntent?
	@State private var _certificate: AssignDroppedCertificate?
	@State private var _tweaksAdded = 0
	@State private var _isTweaksAlertPresented = false

	func body(content: Content) -> some View {
		_dropLayer(content)
			.onReceive(NotificationCenter.default.publisher(for: .assignOpenedFiles)) { note in
				guard listens, let urls = note.object as? [URL] else { return }
				let raw = note.userInfo?["intent"] as? String
				let intent: SignIntent? = raw == "install" ? .install : (raw == "share" ? .share : (raw == "another" ? .anotherDevice : nil))
				_handle(urls, intent: intent)
			}
			.confirmationDialog(
				_droppedApps.count == 1 ? _droppedApps[0].lastPathComponent : String.localized("%lld apps", arguments: _droppedApps.count),
				isPresented: $_isAskingPresented,
				titleVisibility: .visible
			) {
				if _droppedApps.count == 1 {
					Button(String.localized("Sign & Install")) { _import(then: .install) }
					Button(String.localized("Sign & Share")) { _import(then: .share) }
					Button(String.localized("Sign for Another Device")) { _import(then: .anotherDevice) }
				}
				Button(String.localized("Just Import")) { _import(then: nil) }
				Button(String.localized("Cancel"), role: .cancel) { _droppedApps = [] }
			}
			.alert(String.localized("Tweaks added"), isPresented: $_isTweaksAlertPresented) {
				Button(String.localized("OK"), role: .cancel) {}
			} message: {
				Text(String.localized("%lld tweak files were added to your default signing options.", arguments: _tweaksAdded))
			}
			.onChange(of: _imported.first?.uuid) { _ in
				guard _waitingForImport, let latest = _imported.first else { return }
				_waitingForImport = false
				_intent = _pendingIntent
				_pendingIntent = nil
				_signing = AnyApp(base: latest)
			}
			.fullScreenCover(item: $_signing) { app in
				SigningView(app: app.base, intent: _intent)
			}
			.sheet(item: $_certificate) { cert in
				CertificatesAddView(p12URL: cert.p12, provisionURL: cert.provision)
			}
	}

	@ViewBuilder
	private func _dropLayer(_ content: Content) -> some View {
		if acceptsDrops {
			content.assignFileDrop(
				types,
				title: types.contains(.ipa) ? String.localized("Drop to add to Assign") : String.localized("Drop .p12 and .mobileprovision"),
				systemImage: types.contains(.ipa) ? "square.and.arrow.down.on.square" : "person.text.rectangle"
			) { urls in
				_handle(urls, intent: nil)
			}
		} else {
			content
		}
	}

	private func _handle(_ urls: [URL], intent: SignIntent?) {
		if let cert = AssignDroppedCertificate(urls) {
			_certificate = cert
		}
		let tweaks = urls.filter { ["dylib", "deb"].contains($0.pathExtension.lowercased()) }
		if !tweaks.isEmpty {
			for url in tweaks {
				FileManager.default.moveAndStore(url, with: "AssignTweak") { stored in
					OptionsManager.shared.options.injectionFiles.append(stored)
				}
			}
			_tweaksAdded = tweaks.count
			_isTweaksAlertPresented = true
		}
		let apps = urls.filter { ["ipa", "tipa"].contains($0.pathExtension.lowercased()) }
		guard !apps.isEmpty else { return }
		_droppedApps = apps
		if let intent {
			_import(then: intent)
		} else {
			_isAskingPresented = true
		}
	}

	private func _import(then intent: SignIntent?) {
		_pendingIntent = intent
		_waitingForImport = intent != nil
		AssignDrop.importApps(_droppedApps)
		_droppedApps = []
	}
}

extension View {
	/// Accepts dropped IPAs (with an options sheet) and certificate files.
	func assignDropImport(_ types: [UTType] = AssignDrop.ipaTypes + AssignDrop.certificateTypes) -> some View {
		modifier(_AssignDropImport(types: types))
	}

	/// Handles files opened from Files, the share sheet and Shortcuts. Use once, at the app root.
	func assignOpenedFilesHandler() -> some View {
		modifier(_AssignDropImport(types: AssignDrop.ipaTypes, acceptsDrops: false, listens: true))
	}
}
