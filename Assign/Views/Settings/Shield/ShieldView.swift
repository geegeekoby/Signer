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
				Button(.localized("Install Shield (block revokes)"), systemImage: "shield.lefthalf.filled") {
					_open("/shield.mobileconfig")
				}
				Button(.localized("Install Shield and hold iOS updates"), systemImage: "arrow.down.circle.dotted") {
					_open("/shield-updates.mobileconfig")
				}
			} header: {
				Text(.localized("Install"))
			} footer: {
				Text(.localized("Safari downloads a profile. Then open Settings, tap Profile Downloaded, then Install. Afterwards go to General, VPN & Device Management, DNS and make sure Assign Shield is selected. Pick one of the two profiles, not both."))
			}
			
			Section {
				Text(.localized("Shield only blocks Apple's certificate-check servers. App Store, iCloud and Apple ID sign-in keep working. If a brand-new app won't open, switch Shield off for a moment, open the app once, then switch it back on."))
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
		.onAppear { _check() }
	}
	
	// MARK: Actions
	private func _open(_ path: String) {
		let trimmed = _base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
		let root = trimmed.isEmpty ? ShieldView.defaultBase : trimmed
		guard let url = URL(string: root + path) else { return }
		UIApplication.shared.open(url)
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
