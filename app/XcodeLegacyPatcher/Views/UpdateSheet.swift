// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import AppKit
import SwiftUI

struct UpdateSheet: View {
    @Bindable var state: AppState
    let onDismiss: () -> Void

    @State private var isInstalling = false
    @State private var statusText = ""
    @State private var progress: Double = 0
    @State private var errorMessage: String?
    @State private var infoMessage: String?
    @State private var revealedDMGURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    if let release = state.availableUpdate {
                        Text("Update Available: XcodeLegacyPatcher \(release.version)\(release.isPrerelease ? " (Pre-Release)" : "")")
                            .font(.headline)
                        Text("You currently have version \(AppConfig.appVersion). Updating is optional.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Software Update")
                            .font(.headline)
                        Text("XcodeLegacyPatcher \(AppConfig.appVersion) is up to date.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Toggle("Include Pre-Releases", isOn: Binding(
                    get: { state.includePrereleaseUpdates },
                    set: { enabled in
                        errorMessage = nil
                        infoMessage = nil
                        Task { await state.setIncludePrereleaseUpdates(enabled) }
                    }
                ))
                .toggleStyle(.checkbox)
                .font(.callout)
                .disabled(isInstalling || state.isCheckingForUpdates)
            }

            if let release = state.availableUpdate {
                ScrollView {
                    Text(release.releaseNotes.isEmpty ? "See release page on GitHub for details." : release.releaseNotes)
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 170)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor), lineWidth: 1))

                if state.hasActiveWork {
                    Text("Finish or cancel the active Xcode operation before installing an update.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if isInstalling {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(statusText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: progress, total: 1.0)
                            .progressViewStyle(.linear)
                    }
                }

                if let infoMessage {
                    Text(infoMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                HStack(spacing: 10) {
                    if !isInstalling && revealedDMGURL == nil {
                        Button("Skip This Version") {
                            state.skipAvailableUpdate()
                        }
                        .buttonStyle(.borderless)
                    }

                    Spacer()

                    if isInstalling {
                        Button("Cancel") {
                            UpdateService.shared.cancelActiveInstall()
                        }
                        .buttonStyle(.bordered)
                    } else if let dmgURL = revealedDMGURL {
                        Button("Reveal DMG") {
                            NSWorkspace.shared.activateFileViewerSelecting([dmgURL])
                        }
                        .buttonStyle(.bordered)
                        Button("Close") {
                            onDismiss()
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Later") {
                            onDismiss()
                        }
                        .buttonStyle(.bordered)

                        if release.dmgAssetURL != nil && release.checksumAssetURL != nil {
                            Button("Download & Install") {
                                startInstall(release: release)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(state.hasActiveWork)
                        } else {
                            Button("Open Release Page") {
                                NSWorkspace.shared.open(release.htmlURL)
                                onDismiss()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            } else {
                HStack {
                    if state.isCheckingForUpdates {
                        ProgressView()
                            .controlSize(.small)
                        Text("Checking GitHub Releases...")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Close") {
                        onDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func startInstall(release: UpdateRelease) {
        isInstalling = true
        errorMessage = nil
        infoMessage = nil
        revealedDMGURL = nil
        progress = 0
        statusText = "Preparing update..."
        Task {
            do {
                let outcome = try await UpdateService.shared.downloadAndInstall(
                    release: release,
                    onStatus: { text in
                        Task { @MainActor in statusText = text }
                    },
                    onProgress: { frac in
                        Task { @MainActor in progress = frac }
                    }
                )
                await MainActor.run {
                    isInstalling = false
                    if case let .openedDMGInFinder(dmgURL, reason) = outcome {
                        revealedDMGURL = dmgURL
                        infoMessage = reason
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    isInstalling = false
                    statusText = ""
                    progress = 0
                }
            } catch {
                await MainActor.run {
                    isInstalling = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
