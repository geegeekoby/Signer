//
//  ConnectionTestView.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  "Test connection": runs each on-device install step and shows the result in plain words.
//

import SwiftUI
import IDeviceSwift

struct ConnectionTestView: View {
	@State private var _running = false
	@State private var _results: [ConnectionStepResult] = []

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			Button {
				_run()
			} label: {
				HStack {
					if _running { ProgressView() }
					Text(_running ? String.localized("Testing…") : String.localized("Test connection"))
				}
			}
			.buttonStyle(AssignPillButtonStyle(prominent: false))
			.disabled(_running)
			ForEach(_results) { step in
				VStack(alignment: .leading, spacing: 2) {
					Label(step.title, systemImage: step.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
						.foregroundStyle(step.ok ? AssignTheme.accent : AssignTheme.danger)
						.font(.subheadline.weight(.semibold))
					Text(step.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
				}
			}
			if !_results.isEmpty {
				Button(String.localized("Copy results")) {
					UIPasteboard.general.string = _results.map { "\($0.ok ? "OK" : "FAILED") \($0.title): \($0.detail)" }.joined(separator: "\n")
				}
				.font(.footnote)
			}
		}
	}

	private func _run() {
		_running = true
		_results = []
		DirectInstallManager.shared.refreshVPN()
		Task.detached {
			let results = ConnectionDiagnostics.run()
			await MainActor.run {
				_results = results
				_running = false
			}
		}
	}
}
