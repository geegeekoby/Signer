//
//  AssignDecompileAction.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  "Decompile IPA" from the Apps long-press menu: builds the decompiled zip, then shares it.
//

import UIKit

enum AssignDecompileAction {
	static func run(_ app: AppInfoPresentable) {
		Task { @MainActor in
			do {
				let url = try await IPAInspector.decompile(app)
				AssignHaptics.success()
				AssignShareSheet.present([url])
			} catch {
				UIAlertController.showAlertWithOk(
					title: .localized("Couldn't decompile"),
					message: error.localizedDescription
				)
			}
		}
	}
}
