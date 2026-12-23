// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import AppKit
import SwiftUI

struct CatalogSheet: View {
    @Bindable var state: AppState
    @State private var filter: CatalogFilter = .all

    private enum CatalogFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case xcode27 = "27.x"
        case xcode26 = "26.x"
        case xcode16 = "16.x"
        case xcode15 = "15.x"
        case prerelease = "Beta"

        var id: String { rawValue }
    }

    private var filteredRules: [XcodeCompatibilityRule] {
        state.compatibility.explicitRules.filter { rule in
            switch filter {
            case .all:
                return true
            case .xcode27:
                return rule.xcodePrefix.hasPrefix("27.")
            case .xcode26:
                return rule.xcodePrefix.hasPrefix("26.")
            case .xcode16:
                return rule.xcodePrefix.hasPrefix("16.")
            case .xcode15:
                return rule.xcodePrefix.hasPrefix("15.")
            case .prerelease:
                return rule.isPrerelease
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Xcode & Swift Compatibility Catalog")
                        .font(.headline)
                    Text("Reference mapping of Xcode versions to universal swift.org toolchains and official download links.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") {
                    state.showCatalogSheet = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Picker("Filter", selection: $filter) {
                ForEach(CatalogFilter.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(filteredRules.enumerated()), id: \.element.id) { idx, rule in
                        catalogRow(rule)
                        if idx < filteredRules.count - 1 {
                            Divider()
                        }
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
            }

            Divider()

            HStack(spacing: 14) {
                Text("Reference Portals:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                portalLink("Apple Developer Downloads", key: "apple_downloads", fallback: "https://developer.apple.com/download/all/")
                portalLink("xcodereleases.com", key: "xcodereleases", fallback: "https://xcodereleases.com")
                portalLink("swift.org/install/macos", key: "swift_install_macos", fallback: "https://www.swift.org/install/macos/")
                Spacer()
            }
        }
        .padding(20)
        .frame(width: 720, height: 540)
    }

    private func catalogRow(_ rule: XcodeCompatibilityRule) -> some View {
        let toolchain = state.compatibility.toolchain(version: rule.recommendedSwift)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(rule.title)
                    .font(.body.weight(.semibold))
                if let build = rule.latestBuild {
                    Text("(\(build))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                if let ios = rule.iosSDK {
                    Text("· iOS \(ios) SDK")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(rule.statusLabel)
                    .font(.caption)
                    .foregroundStyle(rule.status == "verified" || rule.status == "prerelease_verified" ? Color.accentColor : .secondary)
            }

            HStack(spacing: 12) {
                Text("Swift required: \(rule.recommendedSwift)")
                    .font(.callout.weight(.medium))
                if let xSwift = rule.xcodeSwift {
                    Text("Xcode ships \(xSwift)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let base = rule.recommendedBaseXcode {
                    Text("Base Xcode: \(base)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let bytes = toolchain?.sizeBytes {
                    Text(AppState.formatBytes(bytes))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if toolchain?.sha256 != nil {
                    Text("SHA-256 + Apple sig")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Apple sig verified")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let notes = rule.notes, !notes.isEmpty {
                Text(notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 14) {
                if let notesURL = rule.releaseNotesURL {
                    linkButton("Xcode Release Notes", url: notesURL)
                }
                if let dlURL = rule.appleDownloadURL {
                    linkButton("Apple .xip", url: dlURL)
                }
                if let pkgURL = toolchain?.pkgURL {
                    linkButton("Swift \(rule.recommendedSwift) .pkg", url: pkgURL)
                }
                if let relURL = toolchain?.releaseURL {
                    linkButton("Swift Release", url: relURL)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func linkButton(_ title: String, url: URL) -> some View {
        Button(title) {
            NSWorkspace.shared.open(url)
        }
        .buttonStyle(.link)
        .font(.caption)
    }

    private func portalLink(_ title: String, key: String, fallback: String) -> some View {
        let raw = state.compatibility.references?[key] ?? fallback
        return Button(title) {
            if let url = URL(string: raw) {
                NSWorkspace.shared.open(url)
            }
        }
        .buttonStyle(.link)
        .font(.caption)
    }
}
