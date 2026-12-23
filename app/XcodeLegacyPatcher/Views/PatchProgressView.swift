// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import SwiftUI

struct PatchProgressView: View {
    @Bindable var state: AppState
    @State private var showLogs = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(state.currentPhaseLabel.isEmpty ? "Running XcodeLegacyPatch" : state.currentPhaseLabel)
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Text(state.progressIndeterminate ? "Working..." : "\(Int((state.progressFraction * 100).rounded()))%")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                }

                HStack {
                    Text("Step \(max(1, state.currentStageIndex)) of \(max(1, state.totalStages))")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text(state.currentStepDetail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            VStack(spacing: 4) {
                if state.progressIndeterminate {
                    ProgressView()
                        .progressViewStyle(.linear)
                } else {
                    ProgressView(value: min(1.0, max(0.0, state.progressFraction)), total: 1.0)
                        .progressViewStyle(.linear)
                }
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 8) {
                Text("Completed Steps")
                    .font(.subheadline.weight(.semibold))
                if state.completedPhases.isEmpty {
                    Text("Starting...")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.completedPhases, id: \.self) { step in
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                            Text(step)
                                .font(.callout)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))

            DisclosureGroup("Live Log Output (\(state.liveLogLines.count) lines)", isExpanded: $showLogs) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(state.liveLogLines.enumerated()), id: \.offset) { idx, line in
                                Text(line)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(idx)
                            }
                        }
                        .padding(8)
                    }
                    .frame(height: 150)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
                    .onChange(of: state.liveLogLines.count) { _, newCount in
                        if newCount > 0 {
                            proxy.scrollTo(newCount - 1, anchor: .bottom)
                        }
                    }
                }
                .padding(.top, 6)
            }

            Spacer()

            HStack {
                Text("Logs saved to ~/Library/Logs/XcodeLegacyPatcher/")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") {
                    state.cancelActiveOperation()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(24)
    }
}
