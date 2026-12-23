// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ToolsSheet: View {
    @Bindable var state: AppState
    @State private var selectedTab = 0

    // Host Patch inputs
    @State private var hostSourceURL: URL?
    @State private var hostOutputName = "Xcode-HostPatched.app"
    @State private var hostMinOS = ""
    @State private var quarantineIntelligence = false

    // Device Support inputs
    @State private var deviceSourceURL: URL?
    @State private var deviceStageDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Downloads/xlp-device-support")

    @State private var isRunning = false
    @State private var outputText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Utility Tools")
                    .font(.headline)
                Spacer()
                Button("Close") {
                    state.showToolsSheet = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Picker("Tool", selection: $selectedTab) {
                Text("Host OS Gate Patch").tag(0)
                Text("Device Support DDIs").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if selectedTab == 0 {
                hostPatchTab
            } else {
                deviceSupportTab
            }

            if isRunning {
                VStack(alignment: .leading, spacing: 6) {
                    Text(selectedTab == 0 ? "Patching host macOS version gate..." : "Extracting and auditing device support packages...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }

            if !outputText.isEmpty {
                ScrollView {
                    Text(outputText)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 140)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            if hostMinOS.isEmpty, let osVer = state.host?.osVersion {
                hostMinOS = osVer
            }
        }
    }

    private var hostPatchTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Lower LSMinimumSystemVersion on a same-architecture Xcode bundle so it launches on an older macOS release.")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack {
                Text(hostSourceURL?.path ?? "Select source Xcode .app or .xip")
                    .font(.callout)
                    .foregroundStyle(hostSourceURL == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Choose...") {
                    hostSourceURL = pickXcodeFile()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack {
                Text("Target macOS:")
                    .font(.callout)
                TextField("e.g. 15.0", text: $hostMinOS)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 110)

                Text("Output:")
                    .font(.callout)
                TextField("Xcode-HostPatched.app", text: $hostOutputName)
                    .textFieldStyle(.roundedBorder)
            }

            Toggle("Quarantine OS-coupled IDEIntelligence plugins", isOn: $quarantineIntelligence)
                .font(.callout)

            HStack {
                Spacer()
                Button(isRunning ? "Patching..." : "Run Host Gate Patch") {
                    runHostPatch()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isRunning || hostSourceURL == nil)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
    }

    private var deviceSupportTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Safely extract ARM64 CandidateDDIs and audit MobileDevice.pkg without overwriting x86_64 CoreDevice.framework.")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack {
                Text(deviceSourceURL?.path ?? "Select target Xcode .app or .xip")
                    .font(.callout)
                    .foregroundStyle(deviceSourceURL == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Choose...") {
                    deviceSourceURL = pickXcodeFile()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack {
                Text("Stage folder: \(deviceStageDir.path)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Reveal") {
                    NSWorkspace.shared.open(deviceStageDir)
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }

            HStack {
                Spacer()
                Button(isRunning ? "Staging..." : "Stage Device Support") {
                    runDeviceStage()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isRunning || deviceSourceURL == nil)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
    }

    private func runHostPatch() {
        guard let source = hostSourceURL else { return }
        let out = URL(fileURLWithPath: "/Applications").appendingPathComponent(hostOutputName)
        isRunning = true
        outputText = ""
        Task {
            do {
                let text = try await XLPRunner.shared.runHostPatch(
                    sourceXcode: source,
                    outputXcode: out,
                    minOS: hostMinOS.isEmpty ? nil : hostMinOS,
                    disableIntelligencePlugins: quarantineIntelligence,
                    force: true,
                    onLogLine: { line in
                        Task { @MainActor in outputText.append(line + "\n") }
                    }
                )
                await MainActor.run {
                    if outputText.isEmpty { outputText = text }
                    isRunning = false
                }
                await state.refreshEnvironment()
            } catch let err as XLPGUIError {
                await MainActor.run {
                    isRunning = false
                    state.showToolsSheet = false
                    state.presentError(err)
                }
            } catch {
                await MainActor.run {
                    isRunning = false
                    outputText = "Error: \(error.localizedDescription)"
                }
            }
        }
    }

    private func runDeviceStage() {
        guard let source = deviceSourceURL else { return }
        isRunning = true
        outputText = ""
        Task {
            do {
                let text = try await XLPRunner.shared.runDeviceSupportStage(
                    targetXcode: source,
                    stageDir: deviceStageDir,
                    onLogLine: { line in
                        Task { @MainActor in outputText.append(line + "\n") }
                    }
                )
                await MainActor.run {
                    if outputText.isEmpty { outputText = text }
                    isRunning = false
                }
            } catch let err as XLPGUIError {
                await MainActor.run {
                    isRunning = false
                    state.showToolsSheet = false
                    state.presentError(err)
                }
            } catch {
                await MainActor.run {
                    isRunning = false
                    outputText = "Error: \(error.localizedDescription)"
                }
            }
        }
    }

    private func pickXcodeFile() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.applicationBundle]
        if let xip = UTType(filenameExtension: "xip") { types.append(xip) }
        panel.allowedContentTypes = types
        return panel.runModal() == .OK ? panel.url : nil
    }
}
