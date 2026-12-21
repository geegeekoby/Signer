//
//  CertificateInstallRoute.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Apps signed with an imported certificate (a developer or enterprise .p12) install the way
//  KSign does: iOS's own installer fetches the IPA from Assign's local server (itms-services).
//  That needs no loopback VPN and no pairing. With Assign Shield (DNS) on, iOS can't reach
//  Apple's revoke checks. Apps signed with an Apple ID keep the on-device (idevice) install,
//  because iOS 27 won't start itms-services installs of free Apple ID apps.
//

import Foundation
import Security

enum CertificateInstallRoute {
	/// True when this signed app was signed with an imported certificate rather than an Apple ID.
	static func usesServerInstall(for app: AppInfoPresentable) -> Bool {
		// 2.13.30: an imported IPA that already has a signature installs through iOS's own installer too,
		// the same way opening or AirDropping it does, with no pairing.
		guard app.isSigned else { return hasBundleSignature(app) }
		if let cert = Storage.shared.getCertificate(from: app) {
			return !isAppleIDCertificate(cert)
		}
		// Not signed with a certificate in Assign (Signing Type Modify, or the certificate was deleted).
		guard let dir = Storage.shared.getAppDirectory(for: app) else { return false }
		let profile = dir.appendingPathComponent("embedded.mobileprovision")
		if FileManager.default.fileExists(atPath: profile.path) {
			return !profileNamesAppleDevelopment(profile)
		}
		// 2.13.30: no profile means an App Store or ad-hoc signature that Assign didn't make with an Apple ID.
		// If the bundle signature is still there, iOS's own installer can install it without pairing.
		return hasBundleSignature(app)
	}

	/// True when the app bundle still has its _CodeSignature/CodeResources.
	static func hasBundleSignature(_ app: AppInfoPresentable) -> Bool {
		guard let dir = Storage.shared.getAppDirectory(for: app) else { return false }
		return FileManager.default.fileExists(atPath: dir.appendingPathComponent("_CodeSignature/CodeResources").path)
	}

	/// Apple ID signing stores its key as key.pem and names the certificate "Apple ID • …".
	static func isAppleIDCertificate(_ cert: CertificatePair) -> Bool {
		if let nickname = cert.nickname, nickname.hasPrefix("Apple ID") { return true }
		guard let dir = Storage.shared.getUuidDirectory(for: cert),
			  let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return false }
		return files.contains { $0.lowercased().hasSuffix(".pem") }
	}

	private static func profileNamesAppleDevelopment(_ url: URL) -> Bool {
		guard let data = try? Data(contentsOf: url) else { return false }
		// Development profiles are issued by "Apple Worldwide Developer Relations".
		return data.range(of: Data("Apple Worldwide Developer Relations".utf8)) != nil
			&& CertificateReader(url).decoded?.ProvisionsAllDevices != true
	}

	/// 0 = fully local (HTTPS with the bundled localhost certificate), 1 = semi local
	/// (manifest from an HTTPS generator, IPA over plain HTTP from this iPhone).
	/// The fully local route only works while its TLS certificate is valid, so an expired one
	/// falls back to semi local instead of failing the download.
	static func serverMethod() -> Int {
		localTLSCertificateIsValid() ? 0 : 1
	}

	static func localTLSCertificateIsValid(now: Date = Date()) -> Bool {
		guard let url = ServerInstaller.getUrl("server", ext: "crt"),
			  let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
		// Take the leaf (first) certificate in the PEM file.
		guard let begin = text.range(of: "-----BEGIN CERTIFICATE-----"),
			  let end = text.range(of: "-----END CERTIFICATE-----", range: begin.upperBound..<text.endIndex) else { return false }
		let base64 = text[begin.upperBound..<end.lowerBound].components(separatedBy: .whitespacesAndNewlines).joined()
		guard let der = Data(base64Encoded: base64),
			  let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return false }
		guard let notAfter = notAfterDate(of: der) else {
			// Couldn't read the date: assume valid rather than switching routes.
			_ = certificate
			return true
		}
		// Leave a day of margin.
		return notAfter.timeIntervalSince(now) > 24 * 3600
	}

	/// Minimal DER walk: Certificate -> tbsCertificate -> validity -> notAfter (UTCTime or GeneralizedTime).
	static func notAfterDate(of der: Data) -> Date? {
		let bytes = [UInt8](der)
		var index = 0
		func readTLV() -> (tag: UInt8, start: Int, length: Int)? {
			guard index + 1 < bytes.count else { return nil }
			let tag = bytes[index]
			index += 1
			var length = Int(bytes[index])
			index += 1
			if length & 0x80 != 0 {
				let count = length & 0x7F
				guard count > 0, count <= 4, index + count <= bytes.count else { return nil }
				length = 0
				for _ in 0..<count { length = (length << 8) | Int(bytes[index]); index += 1 }
			}
			guard index + length <= bytes.count else { return nil }
			let start = index
			index += length
			return (tag, start, length)
		}
		guard let cert = readTLV(), cert.tag == 0x30 else { return nil }
		index = cert.start
		guard let tbs = readTLV(), tbs.tag == 0x30 else { return nil }
		index = tbs.start
		// Optional [0] version.
		if index < bytes.count, bytes[index] == 0xA0 { _ = readTLV() }
		guard let serial = readTLV(), serial.tag == 0x02 else { return nil }   // serialNumber
		guard let sigAlg = readTLV(), sigAlg.tag == 0x30 else { return nil }   // signature
		guard let issuer = readTLV(), issuer.tag == 0x30 else { return nil }   // issuer
		guard let validity = readTLV(), validity.tag == 0x30 else { return nil }
		index = validity.start
		guard let notBefore = readTLV() else { return nil }
		_ = notBefore
		guard let notAfter = readTLV(), notAfter.tag == 0x17 || notAfter.tag == 0x18 else { return nil }
		let text = String(decoding: bytes[notAfter.start..<(notAfter.start + notAfter.length)], as: UTF8.self)
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.timeZone = TimeZone(identifier: "UTC")
		formatter.dateFormat = notAfter.tag == 0x17 ? "yyMMddHHmmss'Z'" : "yyyyMMddHHmmss'Z'"
		return formatter.date(from: text)
	}
}
