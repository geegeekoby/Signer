//
//  AssignTheme.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//
//  Assign's design system: colour tokens, spacing, radii, type, haptics
//  and the shared building blocks (cards, badges, buttons, error cards).
//

import SwiftUI
import UIKit

// MARK: - Tokens

enum AssignTheme {
	static let accentHex = "#14B8A6"

	/// Teal identity. Deeper in light mode for contrast, brighter in dark mode.
	static let accent = Color.assignDynamic(light: 0x0D9488, dark: 0x2DD4BF)
	/// Cool partner colour used at the end of the accent gradient.
	static let accentSecondary = Color.assignDynamic(light: 0x0891B2, dark: 0x22D3EE)
	/// Soft accent wash for chips and icon backgrounds.
	static let accentSoft = Color.assignDynamic(light: 0x0D9488, dark: 0x2DD4BF, lightAlpha: 0.12, darkAlpha: 0.18)

	static let ink = Color(red: 0.043, green: 0.071, blue: 0.125)
	static let inkLight = Color(red: 0.063, green: 0.200, blue: 0.255)

	static let success = Color.assignDynamic(light: 0x059669, dark: 0x34D399)
	static let warning = Color.assignDynamic(light: 0xD97706, dark: 0xFBBF24)
	static let danger = Color.assignDynamic(light: 0xDC2626, dark: 0xF87171)
	static let info = Color.assignDynamic(light: 0x2563EB, dark: 0x60A5FA)

	static let background = Color(.systemGroupedBackground)
	static let surface = Color(.secondarySystemGroupedBackground)
	static let surfaceRaised = Color(.tertiarySystemGroupedBackground)
	static let hairline = Color.primary.opacity(0.07)

	/// Branded hero card: deep ink into a teal glow. Same in light and dark mode.
	static var heroGradient: LinearGradient {
		LinearGradient(
			colors: [ink, inkLight, Color(red: 0.035, green: 0.333, blue: 0.341)],
			startPoint: .topLeading,
			endPoint: .bottomTrailing
		)
	}

	static var accentGradient: LinearGradient {
		LinearGradient(colors: [accent, accentSecondary], startPoint: .topLeading, endPoint: .bottomTrailing)
	}

	/// 4-pt spacing scale.
	enum Space {
		static let xxs: CGFloat = 2
		static let xs: CGFloat = 4
		static let s: CGFloat = 8
		static let m: CGFloat = 12
		static let l: CGFloat = 16
		static let xl: CGFloat = 20
		static let xxl: CGFloat = 28
	}

	/// Corner radii, always continuous.
	enum Radius {
		static let tile: CGFloat = 10
		static let control: CGFloat = 14
		static let card: CGFloat = 20
		static let hero: CGFloat = 26
	}

	/// Space kept clear above the floating tab bar at the end of scrolling content.
	static let tabBarClearance: CGFloat = 28

	static let spring = Animation.spring(response: 0.35, dampingFraction: 0.82)
}

/// Rounded type ramp built on text styles, so Dynamic Type keeps working.
enum AssignFont {
	static let hero = Font.system(.title, design: .rounded).weight(.bold)
	static let title = Font.system(.title2, design: .rounded).weight(.bold)
	static let section = Font.system(.headline, design: .rounded)
	static let rowTitle = Font.system(.body, design: .rounded).weight(.semibold)
	static let label = Font.system(.subheadline, design: .rounded).weight(.semibold)
	static let caption = Font.footnote
	static let overline = Font.caption.weight(.semibold)
}

extension Color {
	static func assignDynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
		Color(UIColor { traits in
			let hex = traits.userInterfaceStyle == .dark ? dark : light
			let alpha = traits.userInterfaceStyle == .dark ? darkAlpha : lightAlpha
			return UIColor(
				red: CGFloat((hex >> 16) & 0xFF) / 255,
				green: CGFloat((hex >> 8) & 0xFF) / 255,
				blue: CGFloat(hex & 0xFF) / 255,
				alpha: alpha
			)
		})
	}
}

// MARK: - Haptics

enum AssignHaptics {
	static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
	static func selection() { UISelectionFeedbackGenerator().selectionChanged() }
	static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
	static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
	static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}

// MARK: - Layout helpers

extension View {
	/// Keeps the last bit of scrolling content clear of the floating tab bar.
	func assignTabBarClearance() -> some View {
		safeAreaInset(edge: .bottom, spacing: 0) {
			Color.clear.frame(height: AssignTheme.tabBarClearance).allowsHitTesting(false)
		}
	}

	/// Card surface with a hairline edge.
	func assignCardBackground(radius: CGFloat = AssignTheme.Radius.card) -> some View {
		background(
			RoundedRectangle(cornerRadius: radius, style: .continuous)
				.fill(AssignTheme.surface)
				.overlay(
					RoundedRectangle(cornerRadius: radius, style: .continuous)
						.strokeBorder(AssignTheme.hairline, lineWidth: 1)
				)
		)
	}
}

// MARK: - Cards and titles

/// A rounded card used across the app.
struct AssignCard<Content: View>: View {
	var padding: CGFloat = AssignTheme.Space.l
	@ViewBuilder var content: () -> Content

	var body: some View {
		VStack(alignment: .leading, spacing: AssignTheme.Space.m) {
			content()
		}
		.padding(padding)
		.frame(maxWidth: .infinity, alignment: .leading)
		.assignCardBackground()
	}
}

/// Section title above cards, with an optional trailing detail.
struct AssignSectionTitle: View {
	let title: String
	var systemImage: String? = nil
	var detail: String? = nil

	var body: some View {
		HStack(spacing: AssignTheme.Space.s) {
			if let systemImage {
				Image(systemName: systemImage)
					.font(.subheadline.weight(.semibold))
					.foregroundStyle(AssignTheme.accent)
					.accessibilityHidden(true)
			}
			Text(title).font(AssignFont.section)
			Spacer()
			if let detail {
				Text(detail).font(.subheadline).foregroundStyle(.secondary)
			}
		}
		.padding(.horizontal, AssignTheme.Space.xs)
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(.isHeader)
	}
}

/// Rounded square holding an SF Symbol.
struct AssignIconTile: View {
	let systemImage: String
	var tint: Color = AssignTheme.accent
	var size: CGFloat = 32
	var filled: Bool = true

	var body: some View {
		Image(systemName: systemImage)
			.font(.system(size: size * 0.48, weight: .semibold))
			.foregroundStyle(filled ? Color.white : tint)
			.frame(width: size, height: size)
			.background(
				RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
					.fill(filled ? AnyShapeStyle(LinearGradient(colors: [tint, tint.opacity(0.78)], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(tint.opacity(0.14)))
			)
			.accessibilityHidden(true)
	}
}

// MARK: - Status badges

enum AssignTone {
	case success, warning, danger, info, neutral, accent

	var color: Color {
		switch self {
		case .success: return AssignTheme.success
		case .warning: return AssignTheme.warning
		case .danger: return AssignTheme.danger
		case .info: return AssignTheme.info
		case .neutral: return .secondary
		case .accent: return AssignTheme.accent
		}
	}
}

/// Small capsule that states a status in words and colour.
struct AssignBadge: View {
	let text: String
	var systemImage: String? = nil
	var tone: AssignTone = .accent
	/// Use on the dark hero card.
	var onDark: Bool = false

	var body: some View {
		HStack(spacing: AssignTheme.Space.xs) {
			if let systemImage {
				Image(systemName: systemImage).imageScale(.small)
			} else {
				Circle().fill(tone.color).frame(width: 6, height: 6)
			}
			Text(text).lineLimit(1)
		}
		.font(.caption.weight(.semibold))
		.foregroundStyle(onDark ? Color.white : tone.color)
		.padding(.horizontal, AssignTheme.Space.s + 2)
		.padding(.vertical, AssignTheme.Space.xs + 1)
		.background(Capsule().fill(tone.color.opacity(onDark ? 0.28 : 0.14)))
		.accessibilityElement(children: .combine)
	}
}

// MARK: - Info and errors

/// An (i) button that shows longer help text only when asked.
struct AssignInfoButton: View {
	let title: String
	let message: String
	@State private var _isPresented = false

	var body: some View {
		Button {
			AssignHaptics.tap()
			_isPresented = true
		} label: {
			Image(systemName: "info.circle")
				.font(.body.weight(.medium))
				.foregroundStyle(AssignTheme.accent)
		}
		.buttonStyle(.borderless)
		.accessibilityLabel(Text(verbatim: title))
		.accessibilityHint(Text(String.localized("Shows more information")))
		.alert(title, isPresented: $_isPresented) {
			Button(.localized("OK"), role: .cancel) {}
		} message: {
			Text(message)
		}
	}
}

/// Friendly error card: what happened, and what to try next.
struct AssignErrorCard: View {
	let title: String
	let message: String
	var suggestion: String? = nil
	var actionTitle: String? = nil
	var action: (() -> Void)? = nil

	var body: some View {
		VStack(alignment: .leading, spacing: AssignTheme.Space.s) {
			HStack(alignment: .firstTextBaseline, spacing: AssignTheme.Space.s) {
				Image(systemName: "exclamationmark.triangle.fill")
					.foregroundStyle(AssignTheme.danger)
					.accessibilityHidden(true)
				Text(title).font(AssignFont.label)
			}
			Text(message)
				.font(.footnote)
				.foregroundStyle(.secondary)
				.textSelection(.enabled)
			if let suggestion {
				HStack(alignment: .firstTextBaseline, spacing: AssignTheme.Space.s) {
					Image(systemName: "lightbulb.fill")
						.foregroundStyle(AssignTheme.warning)
						.accessibilityHidden(true)
					Text(suggestion).font(.footnote)
				}
				.padding(.top, AssignTheme.Space.xxs)
			}
			if let actionTitle, let action {
				Button(actionTitle, action: action)
					.buttonStyle(AssignPillButtonStyle(prominent: false))
					.padding(.top, AssignTheme.Space.xs)
			}
		}
		.padding(AssignTheme.Space.l)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(
			RoundedRectangle(cornerRadius: AssignTheme.Radius.control, style: .continuous)
				.fill(AssignTheme.danger.opacity(0.10))
		)
		.accessibilityElement(children: .combine)
	}
}

// MARK: - Empty state

/// iOS 16-safe empty state (ContentUnavailableView is iOS 17+).
struct AssignEmptyState<Actions: View>: View {
	let systemImage: String
	let title: String
	let message: String
	@ViewBuilder var actions: () -> Actions

	var body: some View {
		VStack(spacing: AssignTheme.Space.m) {
			ZStack {
				Circle().fill(AssignTheme.accentSoft).frame(width: 84, height: 84)
				Image(systemName: systemImage)
					.font(.system(size: 34, weight: .semibold))
					.foregroundStyle(AssignTheme.accent)
			}
			.accessibilityHidden(true)
			Text(title).font(.system(.title3, design: .rounded).weight(.bold))
			Text(message)
				.font(.subheadline)
				.foregroundStyle(.secondary)
				.multilineTextAlignment(.center)
				.padding(.horizontal, AssignTheme.Space.xxl)
			actions()
				.padding(.top, AssignTheme.Space.xs)
		}
		.frame(maxWidth: .infinity)
		.padding(.vertical, AssignTheme.Space.xl)
	}
}

extension AssignEmptyState where Actions == EmptyView {
	init(systemImage: String, title: String, message: String) {
		self.init(systemImage: systemImage, title: title, message: message) { EmptyView() }
	}
}

// MARK: - Buttons

/// Capsule button in the accent colour.
struct AssignPillButtonStyle: ButtonStyle {
	var prominent: Bool = true
	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.font(AssignFont.label)
			.padding(.horizontal, AssignTheme.Space.l)
			.padding(.vertical, AssignTheme.Space.s + 2)
			.foregroundStyle(prominent ? Color.white : AssignTheme.accent)
			.background(
				Capsule().fill(prominent ? AnyShapeStyle(AssignTheme.accentGradient) : AnyShapeStyle(AssignTheme.accentSoft))
			)
			.scaleEffect(configuration.isPressed ? 0.96 : 1)
			.opacity(configuration.isPressed ? 0.85 : 1)
			.animation(AssignTheme.spring, value: configuration.isPressed)
	}
}

/// Full-width primary action.
struct AssignPrimaryButtonStyle: ButtonStyle {
	@Environment(\.isEnabled) private var isEnabled
	var tint: Color? = nil

	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.font(.system(.body, design: .rounded).weight(.semibold))
			.foregroundStyle(.white)
			.frame(maxWidth: .infinity, minHeight: 52)
			.padding(.horizontal, AssignTheme.Space.l)
			.background(
				RoundedRectangle(cornerRadius: AssignTheme.Radius.control, style: .continuous)
					.fill(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(AssignTheme.accentGradient))
			)
			.opacity(isEnabled ? (configuration.isPressed ? 0.88 : 1) : 0.45)
			.scaleEffect(configuration.isPressed ? 0.98 : 1)
			.animation(AssignTheme.spring, value: configuration.isPressed)
	}
}

/// Full-width secondary action.
struct AssignSecondaryButtonStyle: ButtonStyle {
	@Environment(\.isEnabled) private var isEnabled

	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.font(.system(.body, design: .rounded).weight(.semibold))
			.foregroundStyle(AssignTheme.accent)
			.frame(maxWidth: .infinity, minHeight: 48)
			.padding(.horizontal, AssignTheme.Space.l)
			.background(
				RoundedRectangle(cornerRadius: AssignTheme.Radius.control, style: .continuous)
					.fill(AssignTheme.accentSoft)
			)
			.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
			.scaleEffect(configuration.isPressed ? 0.98 : 1)
			.animation(AssignTheme.spring, value: configuration.isPressed)
	}
}

/// Gentle press feedback for tappable cards and tiles.
struct AssignPressableStyle: ButtonStyle {
	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.scaleEffect(configuration.isPressed ? 0.97 : 1)
			.opacity(configuration.isPressed ? 0.9 : 1)
			.animation(AssignTheme.spring, value: configuration.isPressed)
	}
}

// MARK: - Expiry

/// Days-left helper for certificate expiry.
enum AssignExpiry {
	static func daysLeft(_ date: Date?) -> Int? {
		guard let date else { return nil }
		return Calendar.current.dateComponents([.day], from: Date(), to: date).day
	}

	static func tone(days: Int?, revoked: Bool) -> AssignTone {
		if revoked { return .danger }
		guard let days else { return .neutral }
		if days < 0 { return .danger }
		if days < 3 { return .warning }
		return .success
	}

	static func color(days: Int?, revoked: Bool) -> Color {
		tone(days: days, revoked: revoked).color
	}

	static func label(days: Int?, revoked: Bool) -> String {
		if revoked { return .localized("Revoked") }
		guard let days else { return .localized("Unknown expiry") }
		if days < 0 { return .localized("Expired") }
		if days == 0 { return .localized("Expires today") }
		if days == 1 { return .localized("1 day left") }
		return .localized("%lld days left", arguments: days)
	}

	/// Short form for compact rows, e.g. "6d", "Today", "Expired".
	static func short(days: Int?, revoked: Bool) -> String? {
		if revoked { return .localized("Revoked") }
		guard let days else { return nil }
		if days < 0 { return .localized("Expired") }
		if days == 0 { return .localized("Today") }
		return .localized("%lldd", arguments: days)
	}

	static func icon(days: Int?, revoked: Bool) -> String {
		if revoked { return "xmark.seal.fill" }
		guard let days else { return "questionmark.circle" }
		if days < 0 { return "exclamationmark.circle.fill" }
		if days < 3 { return "clock.badge.exclamationmark" }
		return "checkmark.seal.fill"
	}
}
