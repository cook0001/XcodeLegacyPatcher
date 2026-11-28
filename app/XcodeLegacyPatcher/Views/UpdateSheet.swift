import AppKit
import SwiftUI

struct UpdateSheet: View {
    let release: UpdateRelease
    let onDismiss: () -> Void

    @State private var isInstalling = false
    @State private var statusText = ""
    @State private var progress: Double = 0
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Update Available: XcodeLegacyPatcher \(release.version)")
                    .font(.headline)
                Text("You currently have version \(AppConfig.appVersion). Updating is optional.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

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

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 10) {
                Button("Skip This Version") {
                    UpdateService.shared.skip(version: release.version)
                    onDismiss()
                }
                .buttonStyle(.borderless)
                .disabled(isInstalling)

                Spacer()

                Button("Later") {
                    onDismiss()
                }
                .buttonStyle(.bordered)
                .disabled(isInstalling)

                if release.dmgAssetURL != nil && release.checksumAssetURL != nil {
                    Button(isInstalling ? "Installing..." : "Download & Install") {
                        startInstall()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isInstalling)
                } else {
                    Button("Open Release Page") {
                        NSWorkspace.shared.open(release.htmlURL)
                        onDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    private func startInstall() {
        isInstalling = true
        errorMessage = nil
        Task {
            do {
                try await UpdateService.shared.downloadAndInstall(
                    release: release,
                    onStatus: { text in
                        Task { @MainActor in statusText = text }
                    },
                    onProgress: { frac in
                        Task { @MainActor in progress = frac }
                    }
                )
            } catch {
                await MainActor.run {
                    isInstalling = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
