// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

import CryptoKit
import Foundation

struct DownloadProgress: Sendable {
    let bytesWritten: Int64
    let totalBytes: Int64
    let bytesPerSecond: Double

    var fractionCompleted: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(bytesWritten) / Double(totalBytes)))
    }
}

final class DownloadManager: NSObject, @unchecked Sendable {
    static let shared = DownloadManager()

    private let lock = NSLock()
    private var activeTask: URLSessionDownloadTask?
    private var activeContinuation: CheckedContinuation<URL, Error>?
    private var activeDestination: URL?
    private var activeRequiresAppleAuth = false
    private var activeProgressHandler: (@Sendable (DownloadProgress) -> Void)?
    private var activeStartDate = Date()
    private var lastReportDate = Date.distantPast
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 3600
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func downloadFile(
        from url: URL,
        filename: String? = nil,
        expectedSHA256: String? = nil,
        requiresAppleAuth: Bool = false,
        verifySwiftPkgSignature: Bool = false,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: AppConfig.downloadsDirectory, withIntermediateDirectories: true)

        let targetName = filename ?? url.lastPathComponent
        let destination = AppConfig.downloadsDirectory.appendingPathComponent(targetName)

        if fm.fileExists(atPath: destination.path) {
            if let expected = expectedSHA256?.lowercased(), !expected.isEmpty {
                let actual = try Self.sha256Hex(of: destination)
                if actual == expected {
                    if verifySwiftPkgSignature {
                        try Self.verifySwiftPackageSignature(at: destination)
                    }
                    DiagnosticLogger.shared.log(.info, category: "download", "Using verified cached file \(targetName)")
                    let size = (try? fm.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0
                    onProgress(DownloadProgress(bytesWritten: size, totalBytes: max(size, 1), bytesPerSecond: 0))
                    return destination
                } else {
                    DiagnosticLogger.shared.log(.warning, category: "download", "Cached \(targetName) failed SHA-256; re-downloading")
                    try? fm.removeItem(at: destination)
                }
            } else {
                let size = (try? fm.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0
                if size > 1_048_576 {
                    if verifySwiftPkgSignature {
                        if (try? Self.verifySwiftPackageSignature(at: destination)) == nil {
                            DiagnosticLogger.shared.log(.warning, category: "download", "Cached \(targetName) failed Swift Open Source pkg signature check; re-downloading")
                            try? fm.removeItem(at: destination)
                        } else {
                            DiagnosticLogger.shared.log(.info, category: "download", "Using signature-verified cached download \(targetName) (\(size) bytes)")
                            onProgress(DownloadProgress(bytesWritten: size, totalBytes: size, bytesPerSecond: 0))
                            return destination
                        }
                    } else {
                        DiagnosticLogger.shared.log(.info, category: "download", "Using cached download \(targetName) (\(size) bytes)")
                        onProgress(DownloadProgress(bytesWritten: size, totalBytes: size, bytesPerSecond: 0))
                        return destination
                    }
                } else {
                    try? fm.removeItem(at: destination)
                }
            }
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("XcodeLegacyPatcher/\(AppConfig.appVersion)", forHTTPHeaderField: "User-Agent")
        if requiresAppleAuth {
            guard let cookieHeader = AppleAuthService.shared.cookieHeader(for: url) else {
                throw XLPGUIError.appleSessionExpired(detail: "No Apple Developer cookies stored for \(url.host ?? "apple.com")")
            }
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        DiagnosticLogger.shared.log(.info, category: "download", "Starting download of \(targetName) from \(url.host ?? "remote")")

        let downloadedURL: URL = try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            activeContinuation = continuation
            activeDestination = destination
            activeRequiresAppleAuth = requiresAppleAuth
            activeProgressHandler = onProgress
            activeStartDate = Date()
            lastReportDate = Date.distantPast
            let task = session.downloadTask(with: request)
            activeTask = task
            lock.unlock()
            task.resume()
        }

        if let expected = expectedSHA256?.lowercased(), !expected.isEmpty {
            DiagnosticLogger.shared.log(.info, category: "download", "Verifying SHA-256 of \(targetName)...")
            let actual = try Self.sha256Hex(of: downloadedURL)
            if actual != expected {
                try? fm.removeItem(at: downloadedURL)
                throw XLPGUIError.checksumMismatch(file: targetName, expected: expected, actual: actual)
            }
            DiagnosticLogger.shared.log(.info, category: "download", "Verified SHA-256 for \(targetName)")
        }

        if verifySwiftPkgSignature {
            do {
                try Self.verifySwiftPackageSignature(at: downloadedURL)
                DiagnosticLogger.shared.log(.info, category: "download", "Verified Swift Open Source Apple signature for \(targetName)")
            } catch {
                try? fm.removeItem(at: downloadedURL)
                throw error
            }
        }

        return downloadedURL
    }

    func cancelActiveDownload() {
        lock.lock()
        let task = activeTask
        lock.unlock()
        task?.cancel()
    }

    func cacheSizeBytes() -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: AppConfig.downloadsDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func clearCache() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: AppConfig.downloadsDirectory.path) {
            try fm.removeItem(at: AppConfig.downloadsDirectory)
        }
        try fm.createDirectory(at: AppConfig.downloadsDirectory, withIntermediateDirectories: true)
        DiagnosticLogger.shared.log(.info, category: "download", "Cleared download cache")
    }

    static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = try? handle.read(upToCount: 4 * 1024 * 1024)
            guard let chunk, !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func verifySwiftPackageSignature(at pkgURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/pkgutil")
        proc.arguments = ["--check-signature", pkgURL.path]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()

        let outText = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let combined = outText + "\n" + errText

        let ok = proc.terminationStatus == 0 && validateSwiftPkgSignatureOutput(combined)
        if !ok {
            throw XLPGUIError.general(
                title: "Swift Package Signature Verification Failed",
                message: "\(pkgURL.lastPathComponent) did not pass Apple Developer ID signature verification for Swift Open Source and was discarded.",
                phase: "verify_download",
                detail: combined.trimmingCharacters(in: .whitespacesAndNewlines),
                recovery: .retry
            )
        }
    }

    static func validateSwiftPkgSignatureOutput(_ output: String) -> Bool {
        let hasValidStatus = output.contains("signed by a developer certificate issued by Apple for distribution")
        let hasSwiftAuthority = output.contains("Developer ID Installer: Swift Open Source")
            || output.contains("(V9AUD2URP3)")
        return hasValidStatus && hasSwiftAuthority
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        lock.lock()
        let shouldReport = now.timeIntervalSince(lastReportDate) >= 0.25 || totalBytesWritten == totalBytesExpectedToWrite
        let elapsed = max(0.05, now.timeIntervalSince(activeStartDate))
        let handler = activeProgressHandler
        if shouldReport {
            lastReportDate = now
        }
        lock.unlock()

        if shouldReport, let handler {
            let speed = Double(totalBytesWritten) / elapsed
            handler(DownloadProgress(bytesWritten: totalBytesWritten, totalBytes: totalBytesExpectedToWrite, bytesPerSecond: speed))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        lock.lock()
        let destination = activeDestination
        let requiresApple = activeRequiresAppleAuth
        let continuation = activeContinuation
        activeContinuation = nil
        activeTask = nil
        activeDestination = nil
        activeProgressHandler = nil
        lock.unlock()

        guard let destination, let continuation else { return }

        if let http = downloadTask.response as? HTTPURLResponse {
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let finalHost = http.url?.host?.lowercased() ?? ""
            if requiresApple && (http.statusCode == 401 || http.statusCode == 403 || finalHost.contains("idmsa.apple.com") || contentType.contains("text/html")) {
                DiagnosticLogger.shared.log(.warning, category: "download", "Apple download rejected (HTTP \(http.statusCode), host=\(finalHost), content-type=\(contentType))")
                continuation.resume(throwing: XLPGUIError.appleSessionExpired(detail: "HTTP \(http.statusCode), content-type=\(contentType)"))
                return
            }
            if !(200...299).contains(http.statusCode) {
                continuation.resume(throwing: XLPGUIError.general(
                    title: "Download Failed",
                    message: "Server returned HTTP \(http.statusCode) while downloading \(destination.lastPathComponent).",
                    phase: "download",
                    detail: "status=\(http.statusCode) url=\(http.url?.absoluteString ?? "")",
                    recovery: .retry
                ))
                return
            }
        }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            DiagnosticLogger.shared.log(.info, category: "download", "Finished downloading \(destination.lastPathComponent)")
            continuation.resume(returning: destination)
        } catch {
            continuation.resume(throwing: XLPGUIError.general(
                title: "Could Not Save Download",
                message: error.localizedDescription,
                phase: "download",
                detail: String(describing: error),
                recovery: .retry
            ))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        lock.lock()
        let continuation = activeContinuation
        activeContinuation = nil
        activeTask = nil
        activeDestination = nil
        activeProgressHandler = nil
        lock.unlock()

        guard let continuation else { return }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            continuation.resume(throwing: CancellationError())
            return
        }
        DiagnosticLogger.shared.log(.error, category: "download", "Download failed: \(error.localizedDescription)")
        continuation.resume(throwing: XLPGUIError.general(
            title: "Download Interrupted",
            message: error.localizedDescription,
            phase: "download",
            detail: String(describing: error),
            recovery: .retry
        ))
    }
}
