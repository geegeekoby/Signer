//
//  AssignTheme.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//

import SwiftUI

/// Assign's colour, type and card styling in one place.
enum AssignTheme {
	static let accentHex = "#14B8A6"
	static let accent = Color(red: 0.078, green: 0.722, blue: 0.651)
	static let ink = Color(red: 0.055, green: 0.086, blue: 0.157)
	static let inkLight = Color(red: 0.118, green: 0.227, blue: 0.376)
	static let warning = Color(red: 0.96, green: 0.62, blue: 0.04)
	static let danger = Color(red: 0.94, green: 0.27, blue: 0.27)

	static var heroGradient: LinearGradient {
		LinearGradient(colors: [ink, inkLight], startPoint: .topLeading, endPoint: .bottomTrailing)
	}

	static var accentGradient: LinearGradient {
		LinearGradient(colors: [accent, Color(red: 0.13, green: 0.83, blue: 0.93)], startPoint: .topLeading, endPoint: .bottomTrailing)
	}
}

/// A rounded card used across Home and Identity.
struct AssignCard<Content: View>: View {
	var padding: CGFloat = 16
	@ViewBuilder var content: () -> Content

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			content()
		}
		.padding(padding)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(
			RoundedRectangle(cornerRadius: 22, style: .continuous)
				.fill(Color(.secondarySystemGroupedBackground))
		)
	}
}

/// Section title with an SF Symbol, used above cards.
struct AssignSectionTitle: View {
	let title: String
	var systemImage: String? = nil
	var body: some View {
		HStack(spacing: 6) {
			if let systemImage {
				Image(systemName: systemImage).foregroundStyle(AssignTheme.accent)
			}
			Text(title).font(.system(.headline, design: .rounded))
			Spacer()
		}
		.padding(.horizontal, 4)
	}
}

/// iOS 16-safe empty state (ContentUnavailableView is iOS 17+).
struct AssignEmptyState<Actions: View>: View {
	let systemImage: String
	let title: String
	let message: String
	@ViewBuilder var actions: () -> Actions

	var body: some View {
		VStack(spacing: 12) {
			ZStack {
				Circle().fill(AssignTheme.accent.opacity(0.14)).frame(width: 84, height: 84)
				Image(systemName: systemImage)
					.font(.system(size: 34, weight: .semibold))
					.foregroundStyle(AssignTheme.accent)
			}
			Text(title).font(.system(.title3, design: .rounded).weight(.bold))
			Text(message)
				.font(.subheadline)
				.foregroundStyle(.secondary)
				.multilineTextAlignment(.center)
				.padding(.horizontal, 32)
			actions()
		}
		.frame(maxWidth: .infinity)
		.padding(.vertical, 24)
	}
}

extension AssignEmptyState where Actions == EmptyView {
	init(systemImage: String, title: String, message: String) {
		self.init(systemImage: systemImage, title: title, message: message) { EmptyView() }
	}
}

/// Capsule button style in the accent colour.
struct AssignPillButtonStyle: ButtonStyle {
	var prominent: Bool = true
	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.font(.system(.subheadline, design: .rounded).weight(.semibold))
			.padding(.horizontal, 16)
			.padding(.vertical, 10)
			.foregroundStyle(prominent ? Color.white : AssignTheme.accent)
			.background(
				Capsule().fill(prominent ? AnyShapeStyle(AssignTheme.accentGradient) : AnyShapeStyle(AssignTheme.accent.opacity(0.15)))
			)
			.opacity(configuration.isPressed ? 0.75 : 1)
	}
}

/// Days-left helper for certificate expiry.
enum AssignExpiry {
	static func daysLeft(_ date: Date?) -> Int? {
		guard let date else { return nil }
		return Calendar.current.dateComponents([.day], from: Date(), to: date).day
	}

	static func color(days: Int?, revoked: Bool) -> Color {
		if revoked { return AssignTheme.danger }
		guard let days else { return .secondary }
		if days < 0 { return AssignTheme.danger }
		if days < 7 { return AssignTheme.warning }
		return AssignTheme.accent
	}

	static func label(days: Int?, revoked: Bool) -> String {
		if revoked { return .localized("Revoked") }
		guard let days else { return .localized("Unknown expiry") }
		if days < 0 { return .localized("Expired") }
		if days == 0 { return .localized("Expires today") }
		return .localized("%lld days left", arguments: days)
	}
}
