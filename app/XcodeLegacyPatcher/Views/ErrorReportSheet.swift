// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ErrorReportSheet: View {
    @Bindable var state: AppState
    @State private var copiedNotice = false
    @State private var exportNotice: String?

    private var summaryMarkdown: String {
        DiagnosticReportService.generateMarkdownSummary(context: state.makeDiagnosticContext())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: state.activeError != nil ? "exclamationmark.triangle.fill" : "doc.text.magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(state.activeError != nil ? Color.orange : Color.accentColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text(state.activeError?.title ?? "Diagnostics & Error Report")
                        .font(.headline)
                    Text(state.activeError?.message ?? "Export a redacted diagnostic bundle or copy an issue summary.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if let err = state.activeError, err.recoveryAction != .none {
                HStack(spacing: 10) {
                    switch err.recoveryAction {
                    case .signInAgain:
                        Button("Sign In with Apple ID") {
                            state.showErrorReportSheet = false
                            state.showAppleSignInSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                    case .retry:
                        Button("Retry") {
                            state.showErrorReportSheet = false
                            state.startPatchFlow()
                        }
                        .buttonStyle(.borderedProminent)
                    case .installMetalToolchain:
                        Button("Install Metal Toolchain") {
                            state.showErrorReportSheet = false
                            Task { await state.installMetalToolchainAndReverify() }
                        }
                        .buttonStyle(.borderedProminent)
                    case .openLogs:
                        Button("Open Logs Folder") {
                            state.openLogsFolder()
                        }
                        .buttonStyle(.bordered)
                    case .none:
                        EmptyView()
                    }
                    Spacer()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Redacted Report Preview (cookies, tokens, emails, and username removed)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ScrollView {
                    Text(summaryMarkdown)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 220)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
            }

            if let exportNotice {
                Text(exportNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button("Save Report (.zip)...") {
                    saveZipReport()
                }
                .buttonStyle(.borderedProminent)

                Button(copiedNotice ? "Copied" : "Copy Issue Summary") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(summaryMarkdown, forType: .string)
                    copiedNotice = true
                }
                .buttonStyle(.bordered)

                Button("Open Logs") {
                    state.openLogsFolder()
                }
                .buttonStyle(.bordered)

                if let issuesURL = AppConfig.issuesURL {
                    Button("GitHub Issue") {
                        NSWorkspace.shared.open(issuesURL)
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button("Close") {
                    state.showErrorReportSheet = false
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(20)
        .frame(width: 580)
    }

    private func saveZipReport() {
        let panel = NSSavePanel()
        panel.title = "Save Diagnostic Report"
        panel.allowedContentTypes = [.zip]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "XcodeLegacyPatcher-Report-\(formatter.string(from: Date())).zip"

        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            _ = try DiagnosticReportService.exportZipReport(context: state.makeDiagnosticContext(), destinationURL: dest)
            exportNotice = "Saved redacted report to \(dest.lastPathComponent)."
        } catch {
            exportNotice = "Export failed: \(error.localizedDescription)"
        }
    }
}
