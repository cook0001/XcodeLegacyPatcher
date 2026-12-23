// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import AppKit
import SwiftUI

struct SDKManagerSheet: View {
    @Bindable var state: AppState
    let xcode: DetectedXcode

    @State private var inventory: [String: [InstalledSDKEntry]] = [:]
    @State private var selectedPlatformFilter = "All"
    @State private var addSourceMode: TargetSourceMode = .catalog
    @State private var selectedCatalogRelease: XcodeRelease?
    @State private var localSourceURL: URL?
    @State private var setAddedAsDefault = false
    @State private var overwriteExisting = false

    @State private var isLoading = false
    @State private var isMutating = false
    @State private var showSignInSheet = false
    @State private var statusMessage = ""
    @State private var progressFraction: Double = 0
    @State private var progressIndeterminate = false
    @State private var inlineError: String?

    private static let preferredPlatformOrder = [
        "iPhoneOS.platform",
        "iPhoneSimulator.platform",
        "MacOSX.platform",
        "AppleTVOS.platform",
        "AppleTVSimulator.platform",
        "WatchOS.platform",
        "WatchSimulator.platform",
        "XROS.platform",
        "XRSimulator.platform",
        "DriverKit.platform",
    ]

    private var orderedPlatforms: [String] {
        let keys = Set(inventory.keys)
        let ordered = Self.preferredPlatformOrder.filter { keys.contains($0) }
        let remaining = keys.subtracting(ordered).sorted()
        return ordered + remaining
    }

    private var visiblePlatforms: [String] {
        if selectedPlatformFilter == "All" {
            return orderedPlatforms
        }
        return orderedPlatforms.filter { $0 == selectedPlatformFilter }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            platformFilterBar

            installedSDKsList

            addSDKCard

            if isMutating {
                VStack(alignment: .leading, spacing: 6) {
                    Text(statusMessage.isEmpty ? "Updating SDKs..." : statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    if progressIndeterminate {
                        ProgressView()
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView(value: min(1.0, max(0.0, progressFraction)), total: 1.0)
                            .progressViewStyle(.linear)
                    }
                }
            }

            if let err = inlineError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .padding(20)
        .frame(width: 650, height: 560)
        .sheet(isPresented: $showSignInSheet) {
            AppleSignInSheet(
                onSignedIn: {
                    state.isSignedInToApple = AppleAuthService.shared.isSignedIn
                    showSignInSheet = false
                },
                onCancel: {
                    showSignInSheet = false
                }
            )
        }
        .task {
            if selectedCatalogRelease == nil {
                selectedCatalogRelease = state.filteredReleases.first
            }
            await reloadInventory()
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Manage Stacked SDKs — \(xcode.name)")
                    .font(.headline)
                Text(xcode.path.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button {
                Task { await reloadInventory() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isLoading || isMutating)
            .help("Rescan installed SDKs")

            Button("Close") {
                state.sdkManagerTargetXcode = nil
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isMutating)
        }
    }

    private var platformFilterBar: some View {
        HStack(spacing: 8) {
            Text("Platform:")
                .font(.callout)
                .foregroundStyle(.secondary)
            Picker("Platform", selection: $selectedPlatformFilter) {
                Text("All Platforms").tag("All")
                ForEach(orderedPlatforms, id: \.self) { plat in
                    Text(shortPlatformLabel(plat)).tag(plat)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 220)
            Spacer()
            let totalCount = inventory.values.reduce(0) { $0 + $1.count }
            Text("\(totalCount) SDK\(totalCount == 1 ? "" : "s") installed")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var installedSDKsList: some View {
        Group {
            if isLoading && inventory.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Inspecting installed SDKs...")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else if visiblePlatforms.isEmpty {
                Text("No SDKs detected in this Xcode bundle.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(visiblePlatforms, id: \.self) { plat in
                            platformCard(plat, sdks: inventory[plat] ?? [])
                        }
                    }
                    .padding(.trailing, 2)
                }
            }
        }
        .frame(maxHeight: 240)
    }

    private func platformCard(_ plat: String, sdks: [InstalledSDKEntry]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(shortPlatformLabel(plat))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(plat)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .quaternaryLabelColor).opacity(0.14))

            Divider()

            ForEach(Array(sdks.enumerated()), id: \.element.id) { idx, sdk in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(sdk.name)
                                .font(.callout.weight(.medium))
                            if sdk.isDefault {
                                Text("Default")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(sdkDetailLine(sdk))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    if !sdk.isDefault {
                        Button("Set Default") {
                            Task { await setDefault(sdk) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isMutating)
                    }

                    Button("Remove") {
                        Task { await removeSDK(sdk) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isMutating || sdks.count <= 1)
                    .help(sdks.count <= 1 ? "At least one SDK must remain installed per platform" : "Remove \(sdk.name)")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)

                if idx < sdks.count - 1 {
                    Divider()
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
    }

    private var addSDKCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add SDKs to \(xcode.name)")
                .font(.subheadline.weight(.semibold))

            Picker("Source", selection: $addSourceMode) {
                ForEach(TargetSourceMode.allCases) { mode in
                    Text(mode == .localFile ? "Local .xip / .app / .sdk / Archive" : mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(isMutating)

            if addSourceMode == .catalog {
                if state.filteredReleases.isEmpty {
                    Text("Release catalog unavailable. Switch to Local file or refresh the catalog.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Xcode Release", selection: $selectedCatalogRelease) {
                        ForEach(state.filteredReleases) { rel in
                            Text(releaseLabel(rel)).tag(Optional(rel))
                        }
                    }
                    .labelsHidden()
                    .disabled(isMutating)
                }
            } else {
                HStack {
                    Text(localSourceURL?.path ?? "No file or folder selected")
                        .font(.callout)
                        .foregroundStyle(localSourceURL == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Choose...") {
                        pickLocalSDKSource()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isMutating)
                }
            }

            HStack(spacing: 14) {
                Toggle("Set added SDK as default", isOn: $setAddedAsDefault)
                    .font(.callout)
                Toggle("Overwrite if version exists", isOn: $overwriteExisting)
                    .font(.callout)
                Spacer()
                Button(addButtonTitle) {
                    Task { await addSelectedSDKSource() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canAdd || isMutating)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
    }

    private var addButtonTitle: String {
        if isMutating { return "Working..." }
        if addSourceMode == .catalog && !state.isSignedInToApple {
            return "Sign In & Add"
        }
        return "Add SDKs"
    }

    private var canAdd: Bool {
        if addSourceMode == .catalog {
            return selectedCatalogRelease?.downloadURL != nil
        }
        return localSourceURL != nil
    }

    private func reloadInventory() async {
        isLoading = true
        inlineError = nil
        defer { isLoading = false }
        do {
            inventory = try await XLPRunner.shared.runSDKList(
                xcodePath: xcode.path,
                baseXcode: state.selectedBaseXcode?.path
            )
        } catch let err as XLPGUIError {
            inlineError = err.message
        } catch {
            inlineError = error.localizedDescription
        }
    }

    private func addSelectedSDKSource() async {
        inlineError = nil
        if addSourceMode == .catalog && !AppleAuthService.shared.isSignedIn {
            showSignInSheet = true
            return
        }

        isMutating = true
        progressFraction = 0
        progressIndeterminate = false
        defer {
            isMutating = false
            statusMessage = ""
        }

        do {
            let sourceURL: URL
            if addSourceMode == .catalog, let rel = selectedCatalogRelease, let dlURL = rel.downloadURL {
                statusMessage = "Downloading \(rel.displayTitle)..."
                sourceURL = try await DownloadManager.shared.downloadFile(
                    from: dlURL,
                    filename: dlURL.lastPathComponent,
                    expectedSHA256: nil,
                    requiresAppleAuth: true,
                    onProgress: { prog in
                        Task { @MainActor in
                            progressFraction = prog.fractionCompleted * 0.55
                            statusMessage = "Downloading \(rel.displayTitle) (\(AppState.formatBytes(prog.bytesWritten)))"
                        }
                    }
                )
            } else if let local = localSourceURL {
                sourceURL = local
                progressFraction = 0.20
            } else {
                return
            }

            statusMessage = "Installing SDKs into \(xcode.name)..."
            progressIndeterminate = true
            try await XLPRunner.shared.runSDKAdd(
                xcodePath: xcode.path,
                sources: [sourceURL],
                setDefault: setAddedAsDefault,
                overwrite: overwriteExisting,
                baseXcode: state.selectedBaseXcode?.path,
                onEvent: { evt in
                    Task { @MainActor in
                        if let msg = evt.message, !msg.isEmpty {
                            statusMessage = msg
                        }
                        if let step = evt.step, let total = evt.total, total > 0 {
                            progressIndeterminate = false
                            progressFraction = 0.55 + (Double(step) / Double(total)) * 0.45
                        }
                    }
                },
                onLogLine: { line in
                    Task { @MainActor in state.appendLog(line) }
                }
            )
            progressFraction = 1.0
            await reloadInventory()
            await state.refreshEnvironment()
        } catch let err as XLPGUIError {
            inlineError = err.message
        } catch {
            inlineError = error.localizedDescription
        }
    }

    private func setDefault(_ sdk: InstalledSDKEntry) async {
        isMutating = true
        inlineError = nil
        statusMessage = "Setting \(sdk.name) as default..."
        progressIndeterminate = true
        defer {
            isMutating = false
            statusMessage = ""
        }
        do {
            try await XLPRunner.shared.runSDKSetDefault(
                xcodePath: xcode.path,
                version: sdk.version,
                platforms: [sdk.platformName],
                baseXcode: state.selectedBaseXcode?.path
            )
            await reloadInventory()
            await state.refreshEnvironment()
        } catch let err as XLPGUIError {
            inlineError = err.message
        } catch {
            inlineError = error.localizedDescription
        }
    }

    private func removeSDK(_ sdk: InstalledSDKEntry) async {
        isMutating = true
        inlineError = nil
        statusMessage = "Removing \(sdk.name)..."
        progressIndeterminate = true
        defer {
            isMutating = false
            statusMessage = ""
        }
        do {
            try await XLPRunner.shared.runSDKRemove(
                xcodePath: xcode.path,
                version: sdk.version,
                platforms: [sdk.platformName],
                baseXcode: state.selectedBaseXcode?.path
            )
            await reloadInventory()
            await state.refreshEnvironment()
        } catch let err as XLPGUIError {
            inlineError = err.message
        } catch {
            inlineError = error.localizedDescription
        }
    }

    private func pickLocalSDKSource() {
        let panel = NSOpenPanel()
        panel.title = "Select Xcode (.xip/.app) or Standalone SDK (.sdk/.tar.*/.zip)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            localSourceURL = url
        }
    }

    private func shortPlatformLabel(_ platform: String) -> String {
        switch platform {
        case "iPhoneOS.platform": return "iOS"
        case "iPhoneSimulator.platform": return "iOS Simulator"
        case "MacOSX.platform": return "macOS"
        case "AppleTVOS.platform": return "tvOS"
        case "AppleTVSimulator.platform": return "tvOS Simulator"
        case "WatchOS.platform": return "watchOS"
        case "WatchSimulator.platform": return "watchOS Simulator"
        case "XROS.platform": return "visionOS"
        case "XRSimulator.platform": return "visionOS Simulator"
        case "DriverKit.platform": return "DriverKit"
        default: return platform.replacingOccurrences(of: ".platform", with: "")
        }
    }

    private func sdkDetailLine(_ sdk: InstalledSDKEntry) -> String {
        var parts = ["Version \(sdk.version)", sdk.canonicalName]
        if !sdk.productBuild.isEmpty { parts.append("build \(sdk.productBuild)") }
        if !sdk.source.isEmpty { parts.append(sdk.source) }
        return parts.joined(separator: " · ")
    }

    private func releaseLabel(_ release: XcodeRelease) -> String {
        var parts = [release.displayTitle]
        if release.isPrerelease { parts.append("[Pre-Release]") }
        if let ios = release.iosSDKNumber { parts.append("· iOS \(ios)") }
        if let mac = release.sdks?.macOS?.first?.number { parts.append("· macOS \(mac)") }
        return parts.joined(separator: " ")
    }
}
