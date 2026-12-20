//
//  IPAInspector.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  "Decompile IPA": unpacks a library app and writes a readable report of what is inside it:
//  bundle info, the file list, every Mach-O binary (architectures, encryption, signature,
//  linked libraries), the embedded provisioning profile and the entitlements.
//  It does not turn machine code back into source code, and it cannot decrypt App Store binaries.
//

import Foundation
import Zip

enum IPAInspector {
	struct Binary {
		var path: String
		var architectures: [String]
		var encrypted: Bool?
		var signed: Bool
		var teamID: String?
		var libraries: [String]
		var rpaths: [String]
	}

	/// Builds <name>_<version>_decompiled.zip in the Archives folder and returns it.
	static func decompile(_ app: AppInfoPresentable) async throws -> URL {
		try await Task.detached(priority: .userInitiated) {
			guard let appDir = Storage.shared.getAppDirectory(for: app) else {
				throw SigningFileHandlerError.appNotFound
			}
			let fm = FileManager.default
			let work = fm.temporaryDirectory.appendingPathComponent("AssignDecompile_\(UUID().uuidString)", isDirectory: true)
			let payload = work.appendingPathComponent("Payload", isDirectory: true)
			try fm.createDirectory(at: payload, withIntermediateDirectories: true)
			defer { try? fm.removeItem(at: work) }
			let copied = payload.appendingPathComponent(appDir.lastPathComponent)
			try fm.copyItem(at: appDir, to: copied)

			let report = makeReport(bundle: copied, app: app)
			try report.write(to: work.appendingPathComponent("Decompile Report.txt"), atomically: true, encoding: .utf8)

			let zip = work.appendingPathComponent("decompiled.zip")
			try Zip.zipFiles(paths: [payload, work.appendingPathComponent("Decompile Report.txt")], zipFilePath: zip, password: nil, progress: nil)

			try fm.createDirectoryIfNeeded(at: fm.archives)
			let safeName = (app.name ?? "App").replacingOccurrences(of: "/", with: "-")
			let version = (app.version ?? "").replacingOccurrences(of: "/", with: "-")
			var dest = fm.archives.appendingPathComponent("\(safeName)\(version.isEmpty ? "" : "_" + version)_decompiled.zip")
			if fm.fileExists(atPath: dest.path) {
				dest = fm.archives.appendingPathComponent("\(safeName)\(version.isEmpty ? "" : "_" + version)_decompiled_\(Int(Date().timeIntervalSince1970)).zip")
			}
			try fm.moveItem(at: zip, to: dest)
			return dest
		}.value
	}

	static func makeReport(bundle: URL, app: AppInfoPresentable) -> String {
		let fm = FileManager.default
		var out: [String] = []
		out.append("Assign decompile report")
		out.append("Generated \(Date().formatted())")
		out.append("")
		out.append("This report lists what is inside the IPA's app bundle and what its binaries say about themselves.")
		out.append("It does not turn the machine code back into source code, and encrypted (App Store) binaries stay encrypted.")
		out.append("")

		// MARK: Bundle info
		out.append("== App ==")
		let info = (NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any]) ?? [:]
		func line(_ key: String, _ label: String) {
			if let v = info[key] { out.append("\(label): \(v)") }
		}
		line("CFBundleDisplayName", "Display name")
		line("CFBundleName", "Name")
		line("CFBundleIdentifier", "Bundle ID")
		line("CFBundleShortVersionString", "Version")
		line("CFBundleVersion", "Build")
		line("MinimumOSVersion", "Minimum iOS")
		line("CFBundleExecutable", "Executable")
		if let ats = info["NSAppTransportSecurity"] as? [String: Any] { out.append("App Transport Security: \(ats)") }
		if let schemes = info["CFBundleURLTypes"] as? [[String: Any]] {
			let all = schemes.flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }
			if !all.isEmpty { out.append("URL schemes: \(all.joined(separator: ", "))") }
		}
		out.append("Library copy: \(app.isSigned ? "Signed" : "Unsigned")")
		if let cert = Storage.shared.getCertificate(from: app) {
			let name = cert.nickname ?? Storage.shared.getProvisionFileDecoded(for: cert)?.Name ?? "Certificate"
			out.append("Signed in Assign with: \(name)\(cert.revoked ? " (reported revoked)" : "")")
		}
		out.append("")

		// MARK: Files
		var files: [(String, Int64, Bool)] = []
		var total: Int64 = 0
		if let e = fm.enumerator(at: bundle, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]) {
			for case let url as URL in e {
				let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
				let rel = String(url.path.dropFirst(bundle.path.count + 1))
				let isDir = values?.isDirectory == true
				let size = Int64(values?.fileSize ?? 0)
				if !isDir { total += size }
				files.append((rel, size, isDir))
			}
		}
		files.sort { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
		out.append("== Files (\(files.filter { !$0.2 }.count) files, \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))) ==")
		let limit = 3000
		for (rel, size, isDir) in files.prefix(limit) {
			out.append(isDir ? "\(rel)/" : "\(rel)  (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))")
		}
		if files.count > limit { out.append("… \(files.count - limit) more entries") }
		out.append("")

		// MARK: Binaries
		var binaries: [Binary] = []
		let mainExe = (info["CFBundleExecutable"] as? String).map { bundle.appendingPathComponent($0) }
		var candidates: [URL] = []
		if let mainExe, fm.fileExists(atPath: mainExe.path) { candidates.append(mainExe) }
		for (rel, _, isDir) in files where !isDir {
			let url = bundle.appendingPathComponent(rel)
			if url == mainExe { continue }
			if isMachO(url) { candidates.append(url) }
		}
		for url in candidates {
			if let b = inspectBinary(url, relativeTo: bundle) { binaries.append(b) }
		}
		out.append("== Binaries (\(binaries.count)) ==")
		for b in binaries {
			out.append("")
			out.append(b.path)
			out.append("  Architectures: \(b.architectures.isEmpty ? "unknown" : b.architectures.joined(separator: ", "))")
			if let enc = b.encrypted { out.append("  Encrypted (FairPlay): \(enc ? "yes" : "no")") }
			out.append("  Code signature: \(b.signed ? "present" : "none")")
			if let t = b.teamID { out.append("  Team ID: \(t)") }
			if !b.libraries.isEmpty {
				out.append("  Linked libraries (\(b.libraries.count)):")
				for l in b.libraries { out.append("    \(l)") }
			}
			if !b.rpaths.isEmpty {
				out.append("  Runtime search paths:")
				for r in b.rpaths { out.append("    \(r)") }
			}
		}
		out.append("")

		// MARK: Provisioning profile
		out.append("== Provisioning profile ==")
		let profileURL = bundle.appendingPathComponent("embedded.mobileprovision")
		if fm.fileExists(atPath: profileURL.path), let p = CertificateReader(profileURL).decoded {
			out.append("Name: \(p.Name)")
			out.append("Team: \(p.TeamName) (\(p.TeamIdentifier.joined(separator: ", ")))")
			out.append("App ID: \(p.AppIDName)")
			out.append("Expires: \(p.ExpirationDate.formatted())")
			if let all = p.ProvisionsAllDevices { out.append("Provisions all devices (enterprise): \(all ? "yes" : "no")") }
			if let devices = p.ProvisionedDevices { out.append("Provisioned devices: \(devices.count)") }
			out.append("Profile entitlements:")
			for key in (p.Entitlements ?? [:]).keys.sorted() { out.append("  \(key)") }
		} else {
			out.append("No embedded.mobileprovision in this copy.")
		}
		out.append("")

		// MARK: Entitlements
		out.append("== Entitlements in the main executable ==")
		if let mainExe, let data = LCGetMachOEntitlements(mainExe.path),
		   let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] {
			for key in dict.keys.sorted() { out.append("\(key) = \(dict[key] ?? "")") }
		} else {
			out.append("None listed.")
		}
		out.append("")

		// MARK: Extensions
		let appex = files.filter { $0.2 && $0.0.hasSuffix(".appex") }.map { $0.0 }
		if !appex.isEmpty {
			out.append("== Extensions (\(appex.count)) ==")
			out.append(contentsOf: appex)
			out.append("")
		}
		return out.joined(separator: "\n")
	}

	// MARK: Mach-O

	private static func header(_ url: URL, count: Int = 4096) -> Data? {
		guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
		defer { try? fh.close() }
		return try? fh.read(upToCount: count)
	}

	static func isMachO(_ url: URL) -> Bool {
		guard let d = header(url, count: 4), d.count == 4 else { return false }
		let m = [UInt8](d)
		let be = UInt32(m[0]) << 24 | UInt32(m[1]) << 16 | UInt32(m[2]) << 8 | UInt32(m[3])
		let le = UInt32(m[3]) << 24 | UInt32(m[2]) << 16 | UInt32(m[1]) << 8 | UInt32(m[0])
		let magics: Set<UInt32> = [0xFEEDFACE, 0xFEEDFACF, 0xCAFEBABE, 0xCAFEBABF]
		return magics.contains(be) || magics.contains(le)
	}

	private static func u32(_ d: [UInt8], _ at: Int, big: Bool) -> UInt32 {
		guard at + 4 <= d.count else { return 0 }
		let b = Array(d[at..<at + 4])
		return big
			? UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
			: UInt32(b[3]) << 24 | UInt32(b[2]) << 16 | UInt32(b[1]) << 8 | UInt32(b[0])
	}

	private static func archName(_ cpu: UInt32, _ sub: UInt32) -> String {
		switch cpu {
		case 0x0100000C: return (sub & 0x00FFFFFF) == 2 ? "arm64e" : "arm64"
		case 0x0000000C: return "armv\(sub & 0x00FFFFFF)"
		case 0x01000007: return "x86_64"
		case 0x00000007: return "i386"
		default: return String(format: "cpu 0x%x", cpu)
		}
	}

	static func inspectBinary(_ url: URL, relativeTo bundle: URL) -> Binary? {
		guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
		defer { try? fh.close() }
		let fileSize = (try? fh.seekToEnd()) ?? 0
		var slices: [(offset: UInt64, size: UInt64)] = []
		var archs: [String] = []
		guard (try? fh.seek(toOffset: 0)) != nil, let head = try? fh.read(upToCount: 4096) else { return nil }
		let h = [UInt8](head)
		guard h.count >= 8 else { return nil }
		let magicBE = u32(h, 0, big: true)
		if magicBE == 0xCAFEBABE || magicBE == 0xCAFEBABF {
			let is64 = magicBE == 0xCAFEBABF
			let n = min(u32(h, 4, big: true), 16)
			let stride = is64 ? 32 : 20
			for i in 0..<Int(n) {
				let at = 8 + i * stride
				let cpu = u32(h, at, big: true)
				let sub = u32(h, at + 4, big: true)
				let off = is64 ? (UInt64(u32(h, at + 8, big: true)) << 32 | UInt64(u32(h, at + 12, big: true))) : UInt64(u32(h, at + 8, big: true))
				let size = is64 ? (UInt64(u32(h, at + 16, big: true)) << 32 | UInt64(u32(h, at + 20, big: true))) : UInt64(u32(h, at + 12, big: true))
				archs.append(archName(cpu, sub))
				slices.append((off, size))
			}
		} else {
			slices.append((0, fileSize))
		}
		guard let first = slices.first else { return nil }

		// Load commands of the first slice (arm64 comes first in practice for iOS fat files; pick arm64 when present).
		var chosen = first
		if slices.count > 1 {
			for (i, s) in slices.enumerated() where archs[i].hasPrefix("arm64") { chosen = s; break }
		}
		let windowSize = Int(min(chosen.size, 4 * 1024 * 1024))
		guard (try? fh.seek(toOffset: chosen.offset)) != nil, let window = try? fh.read(upToCount: windowSize) else { return nil }
		let w = [UInt8](window)
		guard w.count >= 28 else { return nil }
		let magic = u32(w, 0, big: false)
		let magicSwapped = u32(w, 0, big: true)
		let big = magicSwapped == 0xFEEDFACE || magicSwapped == 0xFEEDFACF
		let m = big ? magicSwapped : magic
		guard m == 0xFEEDFACE || m == 0xFEEDFACF else { return nil }
		let is64 = m == 0xFEEDFACF
		if archs.isEmpty { archs.append(archName(u32(w, 4, big: big), u32(w, 8, big: big))) }
		let ncmds = min(u32(w, 16, big: big), 10000)
		var off = is64 ? 32 : 28
		var libs: [String] = []
		var rpaths: [String] = []
		var encrypted: Bool? = nil
		var signed = false
		var seen = 0
		while off + 8 <= w.count && seen < Int(ncmds) {
			let cmd = u32(w, off, big: big)
			let size = Int(u32(w, off + 4, big: big))
			guard size >= 8 else { break }
			switch cmd {
			case 0x0C, 0x80000018, 0x8000001F, 0x20, 0x80000023: // LOAD_DYLIB, LOAD_WEAK, REEXPORT, LAZY, UPWARD
				let nameOff = Int(u32(w, off + 8, big: big))
				if let s = cstring(w, off + nameOff, end: off + size) {
					libs.append(cmd == 0x80000018 ? s + " (weak)" : s)
				}
			case 0x8000001C: // RPATH
				let nameOff = Int(u32(w, off + 8, big: big))
				if let s = cstring(w, off + nameOff, end: off + size) { rpaths.append(s) }
			case 0x21, 0x2C: // ENCRYPTION_INFO, ENCRYPTION_INFO_64
				encrypted = u32(w, off + 16, big: big) != 0
			case 0x1D: // CODE_SIGNATURE
				signed = u32(w, off + 12, big: big) > 0
			default: break
			}
			off += size
			seen += 1
		}
		if encrypted == nil { encrypted = false }
		let rel = String(url.path.dropFirst(bundle.path.count + 1))
		return Binary(path: rel, architectures: archs, encrypted: encrypted, signed: signed, teamID: MachOGuestInspect.teamID(at: url), libraries: libs, rpaths: rpaths)
	}

	private static func cstring(_ d: [UInt8], _ start: Int, end: Int) -> String? {
		guard start >= 0, start < d.count else { return nil }
		var e = start
		let limit = min(end, d.count)
		while e < limit && d[e] != 0 { e += 1 }
		return String(decoding: d[start..<e], as: UTF8.self)
	}
}
