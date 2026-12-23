// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import Foundation
import Security
import WebKit

struct StoredCookie: Codable, Sendable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expiresDate: Date?
    let isSecure: Bool

    init?(httpCookie: HTTPCookie) {
        self.name = httpCookie.name
        self.value = httpCookie.value
        self.domain = httpCookie.domain
        self.path = httpCookie.path
        self.expiresDate = httpCookie.expiresDate
        self.isSecure = httpCookie.isSecure
    }
}

final class AppleAuthService: @unchecked Sendable {
    static let shared = AppleAuthService()

    private let keychainService = AppConfig.bundleIdentifier
    private let keychainAccount = "apple-developer-download-cookies"
    private let lock = NSLock()
    private var cachedCookies: [StoredCookie] = []

    init() {
        cachedCookies = loadFromKeychain()
    }

    var isSignedIn: Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        let active = cachedCookies.filter { cookie in
            if let exp = cookie.expiresDate, exp <= now { return false }
            return true
        }
        return active.contains { $0.name == "ADCDownloadAuth" || $0.name == "myacinfo" }
    }

    var hasDownloadAuthCookie: Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        return cachedCookies.contains { cookie in
            guard cookie.name == "ADCDownloadAuth" else { return false }
            if let exp = cookie.expiresDate, exp <= now { return false }
            return !cookie.value.isEmpty
        }
    }

    func saveHTTPCookies(_ cookies: [HTTPCookie]) {
        let appleCookies = cookies
            .filter { $0.domain.lowercased().contains("apple.com") }
            .compactMap(StoredCookie.init(httpCookie:))

        guard !appleCookies.isEmpty else { return }

        lock.lock()
        cachedCookies = appleCookies
        lock.unlock()

        saveToKeychain(appleCookies)
        let names = appleCookies.map(\.name).joined(separator: ", ")
        DiagnosticLogger.shared.log(.info, category: "auth", "Stored Apple Developer session cookies in Keychain (\(appleCookies.count) cookies: \(names))")
    }

    func cookieHeader(for url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let now = Date()
        lock.lock()
        let cookies = cachedCookies
        lock.unlock()

        let matching = cookies.filter { cookie in
            if let exp = cookie.expiresDate, exp <= now { return false }
            let domain = cookie.domain.lowercased()
            if domain.hasPrefix(".") {
                let suffix = String(domain.dropFirst())
                return host == suffix || host.hasSuffix(domain)
            }
            return host == domain || host.hasSuffix("." + domain)
        }
        guard !matching.isEmpty else { return nil }
        return matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    @MainActor
    func signOut() async {
        lock.lock()
        cachedCookies = []
        lock.unlock()

        deleteFromKeychain()

        let store = WKWebsiteDataStore.default().httpCookieStore
        let existing = await store.allCookies()
        for cookie in existing where cookie.domain.lowercased().contains("apple.com") {
            await store.deleteCookie(cookie)
        }
        DiagnosticLogger.shared.log(.info, category: "auth", "Signed out and cleared Apple Developer session cookies")
    }

    private func saveToKeychain(_ cookies: [StoredCookie]) {
        guard let data = try? JSONEncoder().encode(cookies) else { return }
        deleteFromKeychain()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: data,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private func loadFromKeychain() -> [StoredCookie] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return [] }
        return (try? JSONDecoder().decode([StoredCookie].self, from: data)) ?? []
    }

    private func deleteFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
