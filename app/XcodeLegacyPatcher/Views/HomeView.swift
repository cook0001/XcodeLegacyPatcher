// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import AppKit
import SwiftUI

struct HomeView: View {
    @Bindable var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            headerSection

            if state.showUpdateBanner, let release = state.availableUpdate {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Update available: XcodeLegacyPatcher \(release.version)\(release.isPrerelease ? " (Pre-Release)" : "")")
                            .font(.callout.weight(.medium))
                        Text("Optional update — install whenever you're ready.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Later") {
                        state.dismissUpdateBannerForSession()
                    }
                    .buttonStyle(.borderless)
                    .font(.callout)
                    Button("View Update") {
                        state.showUpdateSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
            } else if let banner = state.updateStatusBanner {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(.secondary)
                    Text(banner)
                        .font(.callout)
                    Spacer()
                    Button("Dismiss") { state.updateStatusBanner = nil }
                        .buttonStyle(.borderless)
                        .font(.callout)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
            }

            hostSummaryBar

            installedXcodesSection

            if let taskLabel = state.inlineTaskLabel {
                VStack(alignment: .leading, spacing: 6) {
                    Text(taskLabel)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    ProgressView()
                        .progressViewStyle(.linear)
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
            }

            Spacer(minLength: 4)

            primaryActionSection

            Divider()

            footerToolbar
        }
        .padding(24)
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 2) {
                Text("XcodeLegacyPatcher")
                    .font(.title2.weight(.semibold))
                Text("Version \(AppConfig.appVersion) · Side-by-side SDK & toolchain patching for legacy Macs")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                Task { await state.refreshEnvironment() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .help("Rescan installed Xcode bundles")
            .disabled(state.isLoadingEnvironment)
        }
    }

    private var hostSummaryBar: some View {
        HStack(spacing: 16) {
            if let host = state.host {
                Label("\(host.model) (\(host.architecture))", systemImage: "desktopcomputer")
                Text("macOS \(host.osVersion)")
                Text(String(format: "%.0f GB free", host.availableDiskGB))
                Spacer()
                if !host.metalToolchainInstalled {
                    Button("Install Metal Toolchain") {
                        Task { await state.installMetalToolchainAndReverify() }
                    }
                    .buttonStyle(.link)
                    .font(.callout)
                    .disabled(state.isInstallingMetal)
                } else {
                    Text("Metal Toolchain ready")
                        .foregroundStyle(.secondary)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
                Text("Inspecting Mac hardware and installed Xcodes...")
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
    }

    private var installedXcodesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Installed Xcode Bundles")
                .font(.headline)

            if state.installedXcodes.isEmpty && !state.isLoadingEnvironment {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No Xcode installation detected in /Applications.")
                        .font(.callout.weight(.medium))
                    Text("Install a host-compatible base Xcode (such as Xcode 26.6) first, then click refresh.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(state.installedXcodes.enumerated()), id: \.element.id) { index, xcode in
                            xcodeRow(xcode)
                            if index < state.installedXcodes.count - 1 {
                                Divider()
                            }
                        }
                    }
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
                }
                .frame(maxHeight: 200)
            }
        }
    }

    private func xcodeRow(_ xcode: DetectedXcode) -> some View {
        HStack(spacing: 12) {
            Image(systemName: xcode.isPatched ? "wrench.and.screwdriver" : "hammer")
                .font(.title3)
                .foregroundStyle(xcode.isPatched ? Color.accentColor : Color.secondary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(xcode.name)
                        .font(.body.weight(.medium))
                    if xcode.isActiveSelect {
                        Text("Default")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color(nsColor: .quaternaryLabelColor).opacity(0.25), in: Capsule())
                    }
                }
                Text(xcodeSubtitle(xcode))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if xcode.isPatched {
                Button("SDKs") {
                    state.sdkManagerTargetXcode = xcode
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.hasActiveWork)

                Button("Verify") {
                    Task { await state.verifyExistingBundle(xcode) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.isVerifying)
            }

            Button("Open") {
                NSWorkspace.shared.open(xcode.path)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func xcodeSubtitle(_ xcode: DetectedXcode) -> String {
        if let manifest = xcode.manifest, let tgt = manifest.targetVersion {
            let base = manifest.baseVersion ?? xcode.version
            let preTag = manifest.targetPrerelease == true ? " (Pre-Release)" : ""
            if xcode.iosSDKVersions.count > 1 {
                let sdksText = xcode.iosSDKVersions.joined(separator: ", ")
                return "Base \(base) · iOS SDKs \(sdksText)\(preTag) · \(xcode.path.path)"
            }
            return "Base \(base) · SDK \(tgt)\(preTag) · \(xcode.path.path)"
        }
        let archs = xcode.architectures.joined(separator: "/")
        let sdk = xcode.iosSDKVersion.map { "iOS SDK \($0)" } ?? "Xcode \(xcode.version)"
        return "Xcode \(xcode.version) (\(xcode.build)) · \(sdk) · \(archs)"
    }

    private var primaryActionSection: some View {
        VStack(spacing: 8) {
            Button {
                state.openPatchFlow()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch")
                    Text("XcodeLegacyPatch")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(state.installedXcodes.isEmpty)

            Text("Clones your installed Xcode via APFS copy-on-write and installs your selected newer SDKs and Swift toolchain.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var footerToolbar: some View {
        HStack(spacing: 12) {
            Button("Tools") {
                state.showToolsSheet = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("Catalog") {
                state.showCatalogSheet = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(state.isSignedInToApple ? "Apple Account" : "Sign In") {
                state.showAppleSignInSheet = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("Diagnostics") {
                state.activeError = nil
                state.showErrorReportSheet = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            if state.cacheSizeBytes > 0 {
                Button("Clear Cache (\(AppState.formatBytes(state.cacheSizeBytes)))") {
                    state.clearDownloadCache()
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            if let release = state.availableUpdate {
                Button {
                    Task { await state.openUpdatesFromFooter() }
                } label: {
                    Label("Update \(release.version)", systemImage: "arrow.down.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .font(.callout)
            } else {
                Button(state.isCheckingForUpdates ? "Checking..." : "Updates") {
                    Task { await state.openUpdatesFromFooter() }
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .disabled(state.isCheckingForUpdates)
            }
        }
    }
}
