//
//  SelfInstallExit.swift
//  IDeviceKit (MIT) — extended for Assign.
//
//  When an install replaces the app that is performing it. Suspending before installd
//  accepts the package freezes the process that is reading the reply, so the install
//  never finishes and no error is shown. Quit only after the package is on the phone.
//

import Foundation

public enum SelfInstallExit {
	public static func suspendBeforeInstall(replacingSelf: Bool) -> Bool { _ = replacingSelf; return false }

	public static func exitAfterSuccess(replacingSelf: Bool) -> Bool { replacingSelf }

	/// installd often waits until the app leaves before it reports Complete.
	public static func exitWhenProgress(replacingSelf: Bool, percent: UInt64) -> Bool {
		replacingSelf && percent >= 90
	}
}
