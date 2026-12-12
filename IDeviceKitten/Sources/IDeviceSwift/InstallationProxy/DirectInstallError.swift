//
//  DirectInstallError.swift
//  IDeviceKit extension for Assign (MIT).
//  Turns idevice / installd failures into messages a person can act on, and keeps the raw
//  installd error name and code visible.
//

import Foundation
import IDevice

public enum DirectInstallError: LocalizedError, CustomStringConvertible {
	case notPaired
	case vpnOff(String)
	case tunnelFailed(String)
	case message(String)
	/// A failure from idevice. \`step\` says what Assign was doing; code/message come from idevice.
	case ffiDetail(step: String, code: Int32, message: String)

	static func ffi(_ step: String, _ err: UnsafeMutablePointer<IdeviceFfiError>) -> DirectInstallError {
		let message = err.pointee.message.map { String(cString: $0) } ?? ""
		let code = err.pointee.code
		idevice_error_free(err)
		return .ffiDetail(step: step, code: code, message: message)
	}

	public var errorDescription: String? { description }

	public var description: String {
		switch self {
		case .notPaired:
			return "Assign isn't paired with this iPhone yet. Open On-device install setup and finish the Pair step."
		case .vpnOff(let detail):
			return "Can't reach this iPhone at 10.7.0.1. Turn on the loopback VPN (the WireGuard tunnel \"Assign\" with Assign open, or LocalDevVPN/StosVPN) and try again." + (detail.isEmpty ? "" : "\n\nDetail: \(detail)")
		case .tunnelFailed(let detail):
			return "Couldn't open a connection to this iPhone. Check the loopback VPN is on and Developer Mode is still enabled. If you reset or re-paired the phone, pair Assign again.\n\nDetail: \(detail)"
		case .message(let m):
			return m
		case .ffiDetail(let step, let code, let message):
			let installd = InstalldErrorCatalogue.match(message)
			var text = step + "."
			if let installd {
				text += "\n\n" + installd.advice
				text += "\n\ninstalld error: \(installd.name)"
				if let hex = InstalldErrorCatalogue.hexCode(in: message) { text += " (\(hex))" }
			} else if code == -9 || message.contains("InvalidHostID") {
				text += "\n\nThis iPhone no longer recognises Assign's pairing (InvalidHostID). Pair again in On-device install setup."
			} else if let hint = ConnectionDiagnostics.advice(for: message, code: code) {
				text += "\n\n" + hint
			} else if message.contains("DeveloperModeNotEnabled") {
				text += "\n\nDeveloper Mode is off. Turn it on in Settings › Privacy & Security › Developer Mode."
			}
			text += "\n\nRaw: [\(code)] \(message)"
			return text
		}
	}
}

public struct InstalldErrorInfo {
	public let name: String
	public let advice: String
}

/// Known installd / MobileInstallation error names with plain-English advice.
public enum InstalldErrorCatalogue {
	static let known: [(String, String)] = [
		("ApplicationVerificationFailed", "iOS couldn't verify the app's signature. Usually the provisioning profile doesn't include this iPhone, the certificate was revoked, or the free Apple ID's profile has expired. Sign it again with your Apple ID and retry."),
		("MismatchedApplicationIdentifierEntitlement", "An app with this bundle ID is already installed with a different signer. Delete the existing copy from the Home Screen, then install again."),
		("DeviceOSVersionTooLow", "This app needs a newer version of iOS than this iPhone has."),
		("IncorrectArchitecture", "This app wasn't built for this iPhone's processor."),
		("PackageInspectionFailed", "installd couldn't read the IPA. It may be damaged or not a real iOS app. Download or sign it again."),
		("PackageExtractionFailed", "installd couldn't unpack the IPA. There may not be enough free space, or the file is damaged."),
		("ExecutableTwiddleFailed", "The app's main executable is missing or not runnable. Sign the app again."),
		("ApplicationDisallowedFromInstall", "iOS won't allow this app on this iPhone (for example a restricted or blocked bundle ID)."),
		("APIInternalError", "installd hit an internal error. Restart the iPhone and try again."),
		("BundleValidationFailed", "The app bundle failed validation. A required Info.plist key or file may be missing."),
		("InstallProhibited", "Installing apps is restricted on this iPhone (Screen Time or a device management profile)."),
		("UninstallProhibited", "Removing the old copy is restricted on this iPhone."),
		("MissingBundleExecutable", "The app's executable is missing. Sign the app again."),
		("InvalidProvisioningProfile", "The provisioning profile isn't valid for this app or iPhone. Sign it again with your Apple ID."),
		("ProvisioningProfileNotFound", "The app has no provisioning profile. Sign it with your Apple ID first."),
		("ApplicationAlreadyInstalled", "This app is already installed with a signer iOS won't replace. Delete it first."),
		("UnknownDeviceSigningIdentity", "The signing certificate isn't trusted on this iPhone yet."),
		("DeveloperModeNotEnabled", "Developer Mode is off. Turn it on in Settings › Privacy & Security › Developer Mode, restart, then try again.")
	]

	public static func match(_ message: String) -> InstalldErrorInfo? {
		for (name, advice) in known where message.contains(name) {
			return InstalldErrorInfo(name: name, advice: advice)
		}
		if message.contains("0xe8008015") || message.contains("0xe800801c") {
			return InstalldErrorInfo(name: "A valid provisioning profile for this executable was not found", advice: "The profile doesn't cover this iPhone or has expired. Sign the app again with your Apple ID.")
		}
		if message.contains("0xe8008018") {
			return InstalldErrorInfo(name: "The identity used to sign the executable is no longer valid", advice: "The certificate was revoked or expired. Sign the app again so Assign makes a fresh certificate.")
		}
		return nil
	}

	public static func hexCode(in message: String) -> String? {
		guard let r = message.range(of: "0x[0-9a-fA-F]{8}", options: .regularExpression) else { return nil }
		return String(message[r])
	}
}
