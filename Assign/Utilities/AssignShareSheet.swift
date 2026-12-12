//
//  AssignShareSheet.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Presents the share sheet from the topmost view controller that is actually on screen,
//  never from one that is being dismissed or is already presenting something.
//

import UIKit

enum AssignShareSheet {
	/// The topmost view controller that can present right now.
	static func presenter() -> UIViewController? {
		let windows = UIApplication.shared.connectedScenes
			.compactMap { $0 as? UIWindowScene }
			.flatMap { $0.windows }
		guard var vc = (windows.first(where: { $0.isKeyWindow }) ?? windows.first)?.rootViewController else { return nil }
		while true {
			if let next = vc.presentedViewController, !next.isBeingDismissed, next.viewIfLoaded?.window != nil {
				vc = next
			} else if let nav = vc as? UINavigationController, let visible = nav.visibleViewController, visible !== vc {
				vc = visible
			} else if let tab = vc as? UITabBarController, let selected = tab.selectedViewController, selected !== vc {
				vc = selected
			} else {
				break
			}
		}
		// Never present from a controller that is going away or already showing something.
		while (vc.isBeingDismissed || vc.presentedViewController != nil || vc.viewIfLoaded?.window == nil), let parent = vc.presentingViewController {
			vc = parent
		}
		return vc
	}

	/// Shows the share sheet. Calls completion once it has closed (or straight away if it couldn't be shown).
	static func present(_ items: [Any], completion: (() -> Void)? = nil) {
		DispatchQueue.main.async {
			guard let presenter = presenter() else { completion?(); return }
			let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
			if let popover = controller.popoverPresentationController {
				popover.sourceView = presenter.view
				popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
				popover.permittedArrowDirections = []
			}
			controller.completionWithItemsHandler = { _, _, _, _ in
				DispatchQueue.main.async { completion?() }
			}
			presenter.present(controller, animated: true)
		}
	}
}
