// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import AppKit
import SwiftUI

struct PatchResultView: View {
    @Bindable var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if let report = state.lastVerifyReport {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(report.checks.enumerated()), id: \.element.id) { index, check in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: check.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(check.ok ? Color.green : Color.red)
                                    .padding(.top, 1)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(check.displayName)
                                        .font(.callout.weight(.medium))
                                    Text(check.summary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    if let hint = check.hint {
                                        Text(hint)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)

                            if index < report.checks.count - 1 {
                                Divider()
                            }
                        }
                    }
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
                }

                if report.missingMetalToolchain || state.isInstallingMetal {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(state.isInstallingMetal ? "Downloading and installing Metal Toolchain..." : "Metal Toolchain for your base Xcode is not installed yet.")
                                .font(.callout)
                            Spacer()
                            Button(state.isInstallingMetal ? "Installing..." : "Install Metal Toolchain") {
                                Task { await state.installMetalToolchainAndReverify() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(state.isInstallingMetal)
                        }
                        if state.isInstallingMetal {
                            ProgressView()
                                .progressViewStyle(.linear)
                        }
                    }
                    .padding(12)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 10) {
                if let url = state.lastPatchedXcodeURL {
                    Button("Open Patched Xcode") {
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(.bordered)

                    if let matched = state.installedXcodes.first(where: { $0.path.standardizedFileURL == url.standardizedFileURL }) {
                        Button("Manage SDKs") {
                            state.sdkManagerTargetXcode = matched
                        }
                        .buttonStyle(.bordered)
                    }

                    Button("Set as Default CLI") {
                        Task { await state.switchDefaultXcodeSelect(to: url) }
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button("Export Report...") {
                    state.showErrorReportSheet = true
                }
                .buttonStyle(.bordered)

                Button("Done") {
                    state.route = .home
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(24)
    }

    private var header: some View {
        let ok = state.lastVerifyReport?.allOK ?? false
        return HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(ok ? Color.green : Color.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text(ok ? "Patched Xcode Ready" : "Patched Xcode Built With Warnings")
                    .font(.title3.weight(.semibold))
                if let url = state.lastPatchedXcodeURL {
                    Text(url.path)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer()
        }
    }
}
