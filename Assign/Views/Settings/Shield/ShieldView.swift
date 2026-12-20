//
//  ShieldView.swift
//  Assign
//
//  Assign Shield: a DNS profile that stops iOS asking Apple whether signed apps have been revoked.
//

import SwiftUI
import NimbleViews
import UIKit
import Darwin

// MARK: - Status
enum ShieldStatus: Equatable {
	case unknown
	case checking
	case active
	case inactive
	case offline
	
	var title: String {
		switch self {
		case .unknown: return .localized("Not checked yet")
		case .checking: return .localized("Checking…")
		case .active: return .localized("Shield is on: revoke checks are blocked")
		case .inactive: return .localized("Shield is off: revoke checks can get through")
		case .offline: return .localized("Can't tell: no connection")
		}
	}
	
	var icon: String {
		switch self {
		case .unknown: return "questionmark.circle.fill"
		case .checking: return "hourglass"
		case .active: return "checkmark.shield.fill"
		case .inactive: return "xmark.shield.fill"
		case .offline: return "wifi.slash"
		}
	}
	
	var tint: Color {
		switch self {
		case .active: return .green
		case .inactive: return AssignTheme.warning
		default: return .secondary
		}
	}
}

// MARK: - Resolver check
enum ShieldCheck {
	/// Resolves a host and returns its addresses as text, or nil when the lookup fails.
	static func resolve(_ host: String) -> [String]? {
		var hints = addrinfo()
		hints.ai_socktype = SOCK_STREAM
		var res: UnsafeMutablePointer<addrinfo>?
		guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return nil }
		defer { freeaddrinfo(res) }
		var out: [String] = []
		var p: UnsafeMutablePointer<addrinfo>? = first
		while let cur = p {
			var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
			if getnameinfo(cur.pointee.ai_addr, cur.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
				out.append(String(cString: buf))
			}
			p = cur.pointee.ai_next
		}
		return out
	}
	
	/// ocsp.apple.com is one of the hosts Shield blocks. A blocked name resolves to 0.0.0.0 / :: or doesn't resolve at all,
	/// but only counts as blocked if an ordinary name still resolves (otherwise we're simply offline).
	static func run() -> ShieldStatus {
		guard let control = resolve("apple.com"), !control.isEmpty, !control.allSatisfy({ _isBlockedAddress($0) }) else { return .offline }
		guard let ocsp = resolve("ocsp.apple.com"), !ocsp.isEmpty else { return .active }
		return ocsp.allSatisfy({ _isBlockedAddress($0) }) ? .active : .inactive
	}
	
	private static func _isBlockedAddress(_ s: String) -> Bool {
		s == "0.0.0.0" || s == "::" || s == "0:0:0:0:0:0:0:0"
	}
}

// MARK: - View
struct ShieldView: View {
	static let defaultBase = "https://signer-web-uniqu3nam3-4589.vercel.app"
	
	@AppStorage("Assign.shieldBaseURL") private var _base: String = ShieldView.defaultBase
	@State private var _status: ShieldStatus = .unknown
	@AppStorage(ShieldPhone.installedKey) private var _phoneProfile = false
	// 2.13.27: a lookup can find the per-phone profile even if another Assign copy downloaded it.
	@State private var _phoneProfileFound = ShieldPhone.discoveredId != nil
	private var _phoneProfileShown: Bool { _phoneProfile || _phoneProfileFound }
	@State private var _verifyAllowed = false
	@State private var _verifyLeft = 0
	@State private var _verifyBusy = false
	@State private var _verifyError: String? = nil
	
	// MARK: Body
	var body: some View {
		NBList(.localized("Assign Shield")) {
			Section {
				Label {
					Text(_status.title).foregroundStyle(.primary)
				} icon: {
					Image(systemName: _status.icon).foregroundStyle(_status.tint)
				}
				Button(.localized("Check now"), systemImage: "arrow.clockwise") { _check() }
					.disabled(_status == .checking)
			} header: {
				Text(.localized("Status"))
			} footer: {
				Text(.localized("The check looks up ocsp.apple.com. With Shield on it should come back blocked."))
			}
			
			Section {
				Button(.localized("Install Shield for this iPhone"), systemImage: "shield.lefthalf.filled") {
					ShieldPhone.download(base: _base, holdUpdates: false)
				}
				Button(.localized("Install Shield for this iPhone and hold iOS updates"), systemImage: "arrow.down.circle.dotted") {
					ShieldPhone.download(base: _base, holdUpdates: true)
				}
				if _phoneProfileShown {
					Label {
						Text(_verifyAllowed
							? String.localized("Verification allowed for this iPhone: %lld s left", arguments: _verifyLeft)
							: .localized("Verification blocked: ppq.apple.com is blocked for this iPhone"))
					} icon: {
						Image(systemName: _verifyAllowed ? "lock.open.fill" : "lock.fill").foregroundStyle(_verifyAllowed ? AssignTheme.warning : .green)
					}
					Button(.localized("Allow verification (up to 3 minutes)"), systemImage: "checkmark.seal") { _verify("allow") }
						.disabled(_verifyBusy)
					Button(.localized("Block again now"), systemImage: "lock.shield") { _verify("block") }
						.disabled(_verifyBusy || !_verifyAllowed)
				}
				if let e = _verifyError {
					Text(e).font(.footnote).foregroundStyle(.red)
				}
			} header: {
				Text(.localized("One profile: verify a developer certificate"))
			} footer: {
				Text(.localized("Recommended: use one Shield profile. Install Shield for this iPhone once. It replaces Assign Shield (block revokes) with a copy that belongs to this iPhone, and it stays selected. When you install an app signed with a developer or enterprise certificate, Assign allows verification for this iPhone automatically, just before the install starts, for at most 2 minutes. The first time you trust a new certificate can take longer, because you may need to open the app, go to Settings and tap Verify App. For that, tap Allow verification (up to 3 minutes) just before you do. Only this iPhone can reach ppq.apple.com during that time. Once this iPhone has asked Apple to verify, it is blocked again about 45 seconds later, and you can tap Block again now at any time. Turn on Airplane Mode for a few seconds if the change doesn't take effect straight away."))
			}

			Section {
				Button(.localized("Install Shield (block revokes)"), systemImage: "shield.lefthalf.filled") {
					_open("/shield.mobileconfig")
				}
				Button(.localized("Install Shield and hold iOS updates"), systemImage: "arrow.down.circle.dotted") {
					_open("/shield-updates.mobileconfig")
				}
				Button(.localized("Install Shield for first launch (allows verification)"), systemImage: "checkmark.seal") {
					ShieldVerifyProfile.download(base: _base)
				}
			} header: {
				Text(.localized("Other profiles"))
			} footer: {
				Text(.localized("Safari downloads a profile. Then open Settings, tap Profile Downloaded, then Install. Afterwards go to General, VPN & Device Management, DNS and choose which Shield profile is used. Keep all of them installed; switching between them is how you change mode."))
			}

			Section {
				Text(.localized("1. Before you open a new app signed with a developer or enterprise certificate, or before you tap Verify App, go to Settings, General, VPN & Device Management, DNS and choose Assign Shield (first launch)."))
				Text(.localized("2. Open the app, or tap Verify App, and wait until it opens."))
				Text(.localized("3. Go back to DNS and choose Assign Shield (block revokes) again."))
			} header: {
				Text(.localized("Older way: two profiles"))
			} footer: {
				Text(.localized("iOS has to reach Apple's verification server (ppq.apple.com) once to verify a developer or enterprise certificate. The full Shield blocks that server, which is also what stops later revoke checks, so the app stays Not Verified. The first launch profile keeps the other revoke checks blocked and lets only that one verification through. Switching back afterwards keeps anti-revoke protection. Turn on Airplane Mode for a few seconds after each switch so the change takes effect."))
			}
			
			Section {
				Text(.localized("Shield only blocks Apple's certificate-check servers. App Store, iCloud and Apple ID sign-in keep working. If a brand-new app won't open, use the first launch profile above instead of turning Shield off."))
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
			
			Section {
				TextField(ShieldView.defaultBase, text: $_base)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.keyboardType(.URL)
			} header: {
				Text(.localized("Server"))
			} footer: {
				Text(.localized("Where the Shield profile comes from. Leave this alone unless you run your own Assign Web."))
			}
		}
		.onAppear {
			_check()
			Task {
				let found = await ShieldPhone.activePhoneId(timeout: 4)
				_phoneProfileFound = ShieldPhone.discoveredId != nil
				if found != nil || _phoneProfile { _verify("status") }
			}
		}
	}
	
	// MARK: Actions
	private func _open(_ path: String) {
		let trimmed = _base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
		let root = trimmed.isEmpty ? ShieldView.defaultBase : trimmed
		guard let url = URL(string: root + path) else { return }
		UIApplication.shared.open(url)
	}
	
	private func _verify(_ action: String) {
		guard !_verifyBusy else { return }
		_verifyBusy = true
		_verifyError = nil
		let base = _base
		Task {
			do {
				// Use the id of the profile this iPhone is actually using, which another Assign copy may have made.
				let phoneId = await ShieldPhone.activePhoneId(timeout: 4)
				let st = try await ShieldPhone.request(base: base, action: action, id: phoneId)
				await MainActor.run { _verifyAllowed = st.allowed; _verifyLeft = st.secondsLeft; _verifyBusy = false }
			} catch {
				await MainActor.run { _verifyError = String.localized("Couldn't reach the Shield server.") + " " + error.localizedDescription; _verifyBusy = false }
			}
		}
	}

	private func _check() {
		guard _status != .checking else { return }
		_status = .checking
		Task.detached(priority: .utility) {
			let result = ShieldCheck.run()
			await MainActor.run { _status = result }
		}
	}
}
