//
//  VariedTabbarView.swift
//  Assign
//
//  Created by samara on 11.04.2025.
//

import SwiftUI

struct VariedTabbarView: View {
	// The install progress sheet lives here, at the root, so it appears from any tab
	// (Library, Settings refresh buttons, notifications), not only the Library tab.
	@ObservedObject private var _directPresenter = DirectInstallPresenter.shared
	init() {}
	
	var body: some View {
		Group {
			if #available(iOS 18, *) {
				ExtendedTabbarView()
			} else {
				TabbarView()
			}
		}
		.sheet(item: $_directPresenter.job) { job in
			DirectInstallSheet(job: job)
		}
	}
}
