// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import AppKit
import SwiftUI

@main
struct XcodeLegacyPatcherApp: App {
    @State private var state = AppState()
    @State private var autoCheckUpdates = UpdateService.shared.autoCheckEnabled

    var body: some Scene {
        Window("XcodeLegacyPatcher", id: "main") {
            RootContainerView(state: state)
                .frame(minWidth: 600, idealWidth: 640, minHeight: 520, idealHeight: 580)
                .task {
                    await state.bootstrap()
                }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates...") {
                    Task { await state.checkForUpdates(manual: true) }
                }
                Toggle("Automatically Check for Updates", isOn: $autoCheckUpdates)
                    .onChange(of: autoCheckUpdates) { _, newValue in
                        UpdateService.shared.autoCheckEnabled = newValue
                    }
                Toggle("Include Pre-Releases", isOn: Binding(
                    get: { state.includePrereleaseUpdates },
                    set: { newValue in
                        Task { await state.setIncludePrereleaseUpdates(newValue) }
                    }
                ))
            }
            CommandGroup(replacing: .help) {
                Button("Compatibility Catalog...") {
                    state.showCatalogSheet = true
                }
                Divider()
                Button("Export Diagnostic Report...") {
                    state.activeError = nil
                    state.showErrorReportSheet = true
                }
                Button("Open Logs Folder") {
                    state.openLogsFolder()
                }
                if let issuesURL = AppConfig.issuesURL {
                    Divider()
                    Button("Report an Issue on GitHub") {
                        NSWorkspace.shared.open(issuesURL)
                    }
                }
            }
        }
    }
}

struct RootContainerView: View {
    @Bindable var state: AppState

    var body: some View {
        Group {
            switch state.route {
            case .home:
                HomeView(state: state)
            case .patchSetup:
                PatchSetupView(state: state)
            case .patchProgress:
                PatchProgressView(state: state)
            case .patchResult:
                PatchResultView(state: state)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $state.showAppleSignInSheet) {
            AppleSignInSheet(
                onSignedIn: {
                    state.isSignedInToApple = AppleAuthService.shared.isSignedIn
                    state.showAppleSignInSheet = false
                },
                onCancel: {
                    state.showAppleSignInSheet = false
                }
            )
        }
        .sheet(isPresented: $state.showCatalogSheet) {
            CatalogSheet(state: state)
        }
        .sheet(isPresented: $state.showToolsSheet) {
            ToolsSheet(state: state)
        }
        .sheet(item: $state.sdkManagerTargetXcode) { targetXcode in
            SDKManagerSheet(state: state, xcode: targetXcode)
        }
        .sheet(isPresented: $state.showErrorReportSheet) {
            ErrorReportSheet(state: state)
        }
        .sheet(isPresented: $state.showUpdateSheet) {
            UpdateSheet(state: state, onDismiss: {
                state.showUpdateSheet = false
            })
        }
    }
}
