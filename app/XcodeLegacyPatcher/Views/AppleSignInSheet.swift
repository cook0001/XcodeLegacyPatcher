// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import SwiftUI
import WebKit

struct AppleSignInSheet: View {
    let onSignedIn: () -> Void
    let onCancel: () -> Void

    @State private var statusText = "Sign in with your Apple Developer account to authorize direct Xcode downloads."
    @State private var capturedSession = AppleAuthService.shared.isSignedIn

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Developer Sign-In")
                        .font(.headline)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { onCancel() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Done") { onSignedIn() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!capturedSession)
            }
            .padding(14)

            Divider()

            AppleLoginWebView { cookies in
                AppleAuthService.shared.saveHTTPCookies(cookies)
                if AppleAuthService.shared.hasDownloadAuthCookie {
                    capturedSession = true
                    statusText = "Download session authorized and saved in macOS Keychain."
                } else if AppleAuthService.shared.isSignedIn {
                    capturedSession = true
                    statusText = "Signed in. If prompted, wait for the Downloads page to finish loading."
                }
            }
            .frame(minWidth: 540, minHeight: 520)
        }
    }
}

private struct AppleLoginWebView: NSViewRepresentable {
    let onCookiesCaptured: ([HTTPCookie]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCookiesCaptured: onCookiesCaptured)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        let url = URL(string: "https://developer.apple.com/download/all/")!
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCookiesCaptured: ([HTTPCookie]) -> Void

        init(onCookiesCaptured: @escaping ([HTTPCookie]) -> Void) {
            self.onCookiesCaptured = onCookiesCaptured
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                DispatchQueue.main.async {
                    self.onCookiesCaptured(cookies)
                }
            }
        }
    }
}
