//
//  TabEnum.swift
//  Signer
//
//  Created by samara on 22.03.2025.
//  Reworked for Signer's Home / Apps / Discover / Identity layout.
//

import SwiftUI
import NimbleViews

enum TabEnum: String, CaseIterable, Hashable {
	case home
	case apps
	case discover
	case identity
	case settings
	
	var title: String {
		switch self {
		case .home:      return .localized("Home")
		case .apps:      return .localized("Apps")
		case .discover:  return .localized("Discover")
		case .identity:  return .localized("Identity")
		case .settings:  return .localized("Settings")
		}
	}
	
	var icon: String {
		switch self {
		case .home:      return "house.fill"
		case .apps:      return "shippingbox.fill"
		case .discover:  return "safari.fill"
		case .identity:  return "checkmark.seal.fill"
		case .settings:  return "gearshape.fill"
		}
	}
	
	@ViewBuilder
	static func view(for tab: TabEnum) -> some View {
		switch tab {
		case .home: HomeView()
		case .apps: LibraryView()
		case .discover: SourcesView()
		case .identity: IdentityView()
		case .settings: SettingsView()
		}
	}
	
	/// Settings lives behind the gear on Home on iPhone; iPad can add it to the sidebar.
	static var defaultTabs: [TabEnum] {
		return [
			.home,
			.apps,
			.discover,
			.identity
		]
	}
	
	static var customizableTabs: [TabEnum] {
		return [
			.settings
		]
	}
}
