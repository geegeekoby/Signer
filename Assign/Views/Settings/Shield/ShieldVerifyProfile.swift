//
//  ShieldVerifyProfile.swift
//  Assign
//
//  Assign Shield "first launch" profile.
//
//  iOS has to reach ppq.apple.com to verify a developer/enterprise certificate the first time an app
//  from that developer runs (and when you tap Verify App). The full Shield sends every lookup to
//  Assign's DNS, which blocks ppq.apple.com, so that check fails with "Unable to Verify App".
//
//  This profile uses the same Shield DNS, but only for the revoke-check hosts other than PPQ
//  (SupplementalMatchDomains). Lookups for ppq.apple.com go to the normal DNS, so the developer can
//  be verified, while OCSP, CRL, valid.apple.com and certs.apple.com stay blocked. Once the app has
//  opened, the user switches DNS back to the full Shield, which blocks PPQ again.
//

import Foundation

enum ShieldVerifyProfile {
	static let fileName = "Assign-Shield-FirstLaunch.mobileconfig"

	/// Revoke-check hosts routed through Shield DNS by this profile. PPQ hosts are deliberately left out.
	static let matchDomains = [
		"ocsp.apple.com", "ocsp2.apple.com", "ocsp3.apple.com", "ocsp4.apple.com", "ocsp2-lb.apple.com",
		"ocsp2.g.aaplimg.com", "ocsp2-lb.apple.com.akadns.net",
		"valid.apple.com", "crl.apple.com", "crl2.apple.com", "crl3.apple.com", "certs.apple.com",
	]

	static func serverURL(base: String) -> String {
		let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
		let root = trimmed.isEmpty ? ShieldView.defaultBase : trimmed
		return root + "/dns-query"
	}

	static func mobileconfig(base: String) -> Data {
		let domains = matchDomains.map { "\t\t\t\t<string>\(escape($0))</string>" }.joined(separator: "\n")
		let name = "Assign Shield (first launch)"
		let description = "Use this while you open a new app signed with a developer or enterprise certificate for the first time, or tap Verify App. It keeps Apple's revoke checks blocked but lets iOS verify the developer. Afterwards switch DNS back to Assign Shield (block revokes)."
		let xml = """
		<?xml version="1.0" encoding="UTF-8"?>
		<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
		<plist version="1.0">
		<dict>
		\t<key>PayloadContent</key>
		\t<array>
		\t\t<dict>
		\t\t\t<key>DNSSettings</key>
		\t\t\t<dict>
		\t\t\t\t<key>DNSProtocol</key>
		\t\t\t\t<string>HTTPS</string>
		\t\t\t\t<key>ServerURL</key>
		\t\t\t\t<string>\(escape(serverURL(base: base)))</string>
		\t\t\t\t<key>SupplementalMatchDomains</key>
		\t\t\t\t<array>
		\(domains)
		\t\t\t\t</array>
		\t\t\t</dict>
		\t\t\t<key>PayloadDescription</key>
		\t\t\t<string>\(escape(description))</string>
		\t\t\t<key>PayloadDisplayName</key>
		\t\t\t<string>\(escape(name))</string>
		\t\t\t<key>PayloadIdentifier</key>
		\t\t\t<string>com.geegeekoby.assign.shield.verify.dns</string>
		\t\t\t<key>PayloadType</key>
		\t\t\t<string>com.apple.dnsSettings.managed</string>
		\t\t\t<key>PayloadUUID</key>
		\t\t\t<string>5E0B1F57-4C0A-4B7E-9D0B-6A3C1D2E7A22</string>
		\t\t\t<key>PayloadVersion</key>
		\t\t\t<integer>1</integer>
		\t\t</dict>
		\t</array>
		\t<key>PayloadDescription</key>
		\t<string>\(escape(description))</string>
		\t<key>PayloadDisplayName</key>
		\t<string>\(escape(name))</string>
		\t<key>PayloadIdentifier</key>
		\t<string>com.geegeekoby.assign.shield.verify</string>
		\t<key>PayloadOrganization</key>
		\t<string>Assign</string>
		\t<key>PayloadRemovalDisallowed</key>
		\t<false/>
		\t<key>PayloadType</key>
		\t<string>Configuration</string>
		\t<key>PayloadUUID</key>
		\t<string>5E0B1F57-4C0A-4B7E-9D0B-6A3C1D2E7A21</string>
		\t<key>PayloadVersion</key>
		\t<integer>1</integer>
		</dict>
		</plist>
		"""
		return Data(xml.utf8)
	}

	/// Serves the profile from Assign on 127.0.0.1 and opens it in Safari, which offers the download.
	@MainActor
	static func download(base: String) {
		do {
			try AssignProfileServer.shared.serve(mobileconfig(base: base), fileName: fileName) { url in
				DispatchQueue.main.async {
					UIApplication.shared.open(url, options: [:]) { ok in
						if !ok {
							UIAlertController.showAlertWithOk(title: .localized("Error"), message: .localized("Couldn't open Safari to download the Shield profile."))
						}
					}
				}
			}
		} catch {
			UIAlertController.showAlertWithOk(title: .localized("Error"), message: .localized("Couldn't start the download for the Shield profile.") + "\n" + error.localizedDescription)
		}
	}

	private static func escape(_ s: String) -> String {
		s.replacingOccurrences(of: "&", with: "&amp;")
			.replacingOccurrences(of: "<", with: "&lt;")
			.replacingOccurrences(of: ">", with: "&gt;")
	}
}
