// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PatchSetupView: View {
    @Bindable var state: AppState
    @State private var showAdvanced = false
    @State private var pendingExtraRelease: XcodeRelease?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button {
                    state.route = .home
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)

                Spacer()

                Text("Configure XcodeLegacyPatch")
                    .font(.headline)

                Spacer()

                Button("Catalog") {
                    state.showCatalogSheet = true
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .help("Open Xcode & Swift compatibility catalog")

                Button {
                    Task { await state.refreshCatalog(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh Xcode release catalog")
                .disabled(state.isLoadingCatalog)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    baseXcodeCard
                    targetXcodeCard
                    additionalSDKsCard
                    swiftToolchainCard
                    outputCard
                    advancedCard
                }
                .padding(.trailing, 2)
            }

            Divider()

            HStack {
                Text("Stock /Applications/Xcode.app is never modified.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") {
                    state.route = .home
                }
                .buttonStyle(.bordered)

                Button(primaryStartLabel) {
                    state.startPatchFlow()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canStart)
            }
        }
        .padding(24)
        .onChange(of: state.selectedRelease) { _, _ in
            state.syncMatchedToolchainAndOutputName()
        }
        .onChange(of: state.showBetaReleases) { _, _ in
            state.ensureValidSelectedRelease()
        }
        .onChange(of: state.sourceMode) { _, _ in
            state.syncMatchedToolchainAndOutputName()
        }
    }

    private var primaryStartLabel: String {
        let needsAppleAuth = (state.sourceMode == .catalog || state.extraSDKSources.contains(where: \.requiresAppleAuth))
        if needsAppleAuth && !state.isSignedInToApple {
            return "Sign In to Apple & Patch"
        }
        return "Start XcodeLegacyPatch"
    }

    private var canStart: Bool {
        guard state.selectedBaseXcode != nil else { return false }
        if state.sourceMode == .catalog {
            return state.selectedRelease != nil
        }
        return state.localTargetURL != nil
    }

    private var baseXcodeCard: some View {
        sectionCard(title: "Installed Base Xcode") {
            Picker("Base Xcode", selection: $state.selectedBaseXcode) {
                ForEach(state.installedXcodes) { xcode in
                    Text(xcode.displaySummary).tag(Optional(xcode))
                }
            }
            .labelsHidden()
        }
    }

    private var targetXcodeCard: some View {
        sectionCard(title: "Target Xcode & SDKs") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Source", selection: $state.sourceMode) {
                    ForEach(TargetSourceMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if state.sourceMode == .catalog {
                    if state.isLoadingCatalog && state.xcodeReleases.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading Xcode releases from xcodereleases.com...")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else if state.filteredReleases.isEmpty {
                        Text("Catalog unavailable. Refresh or switch to Local .xip or .app.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Target Version", selection: $state.selectedRelease) {
                            ForEach(state.filteredReleases) { release in
                                Text(releaseLabel(release)).tag(Optional(release))
                            }
                        }
                        .labelsHidden()
                    }

                    HStack {
                        Toggle("Show pre-release betas and RCs", isOn: $state.showBetaReleases)
                            .font(.callout)
                        Spacer()
                        if state.isSignedInToApple {
                            Label("Apple Developer signed in", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Sign Out") {
                                Task {
                                    await AppleAuthService.shared.signOut()
                                    state.isSignedInToApple = false
                                }
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        } else {
                            Button("Sign In with Apple ID...") {
                                state.showAppleSignInSheet = true
                            }
                            .buttonStyle(.link)
                            .font(.callout)
                        }
                    }

                    if let rel = state.selectedRelease, rel.isPrerelease {
                        Text(prereleaseNote(for: rel))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let notesURL = state.selectedRelease?.notesURL ?? state.selectedCompatibilityRule?.releaseNotesURL {
                        HStack(spacing: 12) {
                            Button("Xcode Release Notes") {
                                NSWorkspace.shared.open(notesURL)
                            }
                            .buttonStyle(.link)
                            .font(.caption)

                            if let appleURL = state.selectedRelease?.downloadURL ?? state.selectedCompatibilityRule?.appleDownloadURL {
                                Button("Apple Developer .xip") {
                                    NSWorkspace.shared.open(appleURL)
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                            }
                        }
                    }
                } else {
                    HStack {
                        Text(state.localTargetURL?.path ?? "No file selected")
                            .font(.callout)
                            .foregroundStyle(state.localTargetURL == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Choose .xip or .app...") {
                            pickLocalTargetXcode()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if let rule = state.selectedCompatibilityRule, rule.isPrerelease {
                        Text("Pre-Release Xcode: \(rule.notes ?? "Beta SDKs and Swift interfaces may change before final release.")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var additionalSDKsCard: some View {
        sectionCard(title: "Additional SDKs (Multi-SDK Stack)") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Keep base Xcode's existing SDKs alongside target SDKs", isOn: $state.keepBaseSDKs)
                    .font(.callout)

                Text("Stack additional Xcode releases (.xip / .app) or standalone .sdk bundles and archives (.tar.*, .zip) into the same patched Xcode.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if !state.extraSDKSources.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(state.extraSDKSources.enumerated()), id: \.element.id) { idx, item in
                            HStack(spacing: 8) {
                                Image(systemName: item.requiresAppleAuth ? "arrow.down.circle" : "folder")
                                    .foregroundStyle(.secondary)
                                    .font(.caption)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.displayTitle)
                                        .font(.callout.weight(.medium))
                                    Text(item.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Button {
                                    state.removeExtraSDKSource(item)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .help("Remove extra SDK source")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)

                            if idx < state.extraSDKSources.count - 1 {
                                Divider()
                            }
                        }
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
                }

                HStack(spacing: 8) {
                    if !state.filteredReleases.isEmpty {
                        Picker("Extra Catalog Release", selection: $pendingExtraRelease) {
                            Text("Select Xcode release to stack...").tag(Optional<XcodeRelease>.none)
                            ForEach(state.filteredReleases) { rel in
                                Text(releaseLabel(rel)).tag(Optional(rel))
                            }
                        }
                        .labelsHidden()

                        Button("Add Release") {
                            if let rel = pendingExtraRelease {
                                state.addExtraSDKSource(.catalogRelease(rel))
                                pendingExtraRelease = nil
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(pendingExtraRelease == nil)
                    }

                    Button("Add Local .xip / .sdk...") {
                        pickExtraSDKSource()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private var swiftToolchainCard: some View {
        sectionCard(title: "Swift Compiler Toolchain (swift.org)") {
            VStack(alignment: .leading, spacing: 8) {
                if let localSwift = state.localSwiftURL {
                    HStack {
                        Text("Local: \(localSwift.lastPathComponent)")
                            .font(.callout)
                        Spacer()
                        Button("Use Auto Download") {
                            state.localSwiftURL = nil
                            state.syncMatchedToolchainAndOutputName()
                        }
                        .buttonStyle(.link)
                        .font(.callout)
                    }
                } else {
                    HStack {
                        Picker("Swift Toolchain", selection: $state.selectedSwiftToolchain) {
                            ForEach(state.compatibility.toolchains) { tc in
                                Text(tc.displayName).tag(Optional(tc))
                            }
                        }
                        .labelsHidden()

                        Button("Local .pkg...") {
                            pickLocalSwiftToolchain()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Text("Downloaded publicly from download.swift.org (no login required); verified with Apple Developer ID signature and pinned SHA-256 on Swift 6.4.x.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let spec = state.selectedSwiftToolchain {
                        HStack(spacing: 12) {
                            Button("Direct .pkg Link") {
                                NSWorkspace.shared.open(spec.pkgURL)
                            }
                            .buttonStyle(.link)
                            .font(.caption)

                            if let releaseURL = spec.releaseURL {
                                Button("Swift \(spec.swiftVersion) Release Notes") {
                                    NSWorkspace.shared.open(releaseURL)
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                            }

                            if let bytes = spec.sizeBytes {
                                Text(AppState.formatBytes(bytes))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private var outputCard: some View {
        sectionCard(title: "Patched Output Bundle") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("/Applications/")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                    TextField("Xcode-27.2-Legacy.app", text: $state.outputName)
                        .textFieldStyle(.roundedBorder)
                }
                Text("Cloned side-by-side via APFS copy-on-write; replaces any existing bundle with this same name.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var advancedCard: some View {
        DisclosureGroup("Advanced Options", isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Update Xcode reported version (keeps base build for Metal Toolchain)", isOn: $state.patchBundleVersion)
                Toggle("Stamp target DTXcode / DTXcodeBuild metadata for App Store archives", isOn: $state.spoofXcodeMetadata)
                Toggle("Preserve base Xcode's original Swift toolchain side-by-side", isOn: $state.keepBaseToolchain)
                Toggle("Set patched Xcode as default CLI (xcode-select)", isOn: $state.setAsDefaultXcodeSelect)
                Toggle("Skip Metal shader verification check", isOn: $state.skipMetalVerify)
            }
            .font(.callout)
            .padding(.top, 6)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
    }

    private func releaseLabel(_ release: XcodeRelease) -> String {
        var parts = [release.displayTitle]
        if release.isPrerelease { parts.append("[Pre-Release]") }
        if !release.buildNumber.isEmpty { parts.append("(\(release.buildNumber))") }
        if let ios = release.iosSDKNumber { parts.append("· iOS \(ios) SDK") }
        if let sw = release.swiftCompilerNumber { parts.append("· Swift \(sw)") }
        return parts.joined(separator: " ")
    }

    private func prereleaseNote(for release: XcodeRelease) -> String {
        if let notes = state.selectedCompatibilityRule?.notes, !notes.isEmpty {
            return "Pre-Release Xcode: \(notes)"
        }
        return "Pre-Release Xcode: beta SDKs and Swift interfaces may change before final release."
    }

    private func pickLocalTargetXcode() {
        let panel = NSOpenPanel()
        panel.title = "Select Target Xcode .xip or .app"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.applicationBundle]
        if let xipType = UTType(filenameExtension: "xip") {
            types.append(xipType)
        }
        panel.allowedContentTypes = types
        if panel.runModal() == .OK, let url = panel.url {
            state.localTargetURL = url
            state.syncMatchedToolchainAndOutputName()
        }
    }

    private func pickExtraSDKSource() {
        let panel = NSOpenPanel()
        panel.title = "Select Extra Xcode (.xip/.app) or Standalone SDK (.sdk/.tar.*/.zip)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            for url in panel.urls {
                state.addExtraSDKSource(.localPath(url))
            }
        }
    }

    private func pickLocalSwiftToolchain() {
        let panel = NSOpenPanel()
        panel.title = "Select Swift Toolchain .pkg or .xctoolchain"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            state.localSwiftURL = url
        }
    }
}
