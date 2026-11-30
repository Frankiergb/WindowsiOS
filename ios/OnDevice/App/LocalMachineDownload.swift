// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Foundation

struct LocalMachineDownload {
    struct File: Decodable {
        let url: String
        let bytes: Int64
        let sha256: String
    }

    private struct Manifest: Decodable {
        let version: Int
        let files: [String: File]
    }

    enum Update: Sendable {
        case preparing
        case downloading(Double, total: Int64)
        case verifying
    }

    private let configuration: URLSessionConfiguration

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        configuration.waitsForConnectivity = true
        self.configuration = configuration
    }

    static func webURL(_ text: String, relativeTo base: URL? = nil) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: base)?.absoluteURL,
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    func stage(from url: URL, in directory: URL, update: @escaping @Sendable (Update) -> Void) async throws -> URL {
        update(.preparing)
        guard Self.webURL(url.absoluteString) != nil else {
            throw MachineDownloadError.message("Enter an HTTPS link to a Windows machine manifest.")
        }
        let session = URLSession(configuration: configuration, delegate: HTTPSOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from: url)
        try Self.checkResponse(response)
        var data = Data()
        for try await byte in stream {
            guard data.count < 65_536 else {
                throw MachineDownloadError.message("The Windows machine manifest is too large.")
            }
            data.append(byte)
        }

        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: data), manifest.version == 1 else {
            throw MachineDownloadError.message("This link does not contain a supported Windows machine manifest.")
        }
        let disk = manifest.files["windows11.hvsparse"] == nil ? "windows11.img" : "windows11.hvsparse"
        let names = ["code.fd", "vars.fd", disk]
        guard Set(manifest.files.keys) == Set(names) else {
            throw MachineDownloadError.message("The manifest must list the Windows disk, code.fd and vars.fd.")
        }
        let sources = try names.map { name -> (String, File, URL) in
            guard let file = manifest.files[name], file.bytes > 0, file.bytes <= Int64.max / 8,
                  name != "windows11.img" || file.bytes >= 64 << 20,
                  file.sha256.utf8.count == 64, file.sha256.utf8.allSatisfy({
                      (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
                  }),
                  let source = Self.webURL(file.url, relativeTo: response.url) else {
                throw MachineDownloadError.message("The manifest contains invalid information for \(name).")
            }
            return (name, file, source)
        }

        let total = sources.reduce(Int64(0)) { $0 + $1.1.bytes }
        let files = FileManager.default
        let staging = directory.appendingPathComponent(Self.hex(SHA256.hash(data: data)), isDirectory: true)
        if !files.fileExists(atPath: staging.path), files.fileExists(atPath: directory.path) {
            try files.removeItem(at: directory)
        }
        try files.createDirectory(at: staging, withIntermediateDirectories: true)

        let remaining = sources.reduce(Int64(0)) { sum, item in
            let file = staging.appendingPathComponent(item.0)
            return sum + (files.fileExists(atPath: file.path) ? 0 : item.1.bytes)
        }
        let unpackSpace = disk == "windows11.hvsparse" ? manifest.files[disk]?.bytes ?? 0 : 0
        let space = try staging.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = space.volumeAvailableCapacityForImportantUsage, available < remaining + unpackSpace {
            let required = ByteCountFormatter.string(fromByteCount: remaining + unpackSpace, countStyle: .file)
            throw MachineDownloadError.message("Free at least \(required) to download and prepare Windows.")
        }

        var completed: Int64 = 0
        for (name, file, source) in sources {
            try Task.checkCancellation()
            let destination = staging.appendingPathComponent(name)
            if !files.fileExists(atPath: destination.path) {
                let offset = completed
                let progress: @Sendable (Int64) -> Void = { bytes in
                    update(.downloading(Double(offset + bytes) / Double(total), total: total))
                }
                update(.downloading(Double(offset) / Double(total), total: total))
                try await download(from: source, to: destination, file: file, progress: progress, update: update)
            }
            completed += file.bytes
        }

        try Task.checkCancellation()
        return staging
    }

    private func download(
        from url: URL,
        to destination: URL,
        file: File,
        progress: @escaping @Sendable (Int64) -> Void,
        update: @escaping @Sendable (Update) -> Void
    ) async throws {
        let resumeFile = destination.appendingPathExtension("resume")
        let temporary = destination.appendingPathExtension("partial")
        let files = FileManager.default
        if files.fileExists(atPath: temporary.path) { try files.removeItem(at: temporary) }
        defer { try? files.removeItem(at: temporary) }

        let resumeData = try? Data(contentsOf: resumeFile)
        if resumeData != nil { try files.removeItem(at: resumeFile) }
        let transfer = FileTransfer(destination: temporary, expectedBytes: file.bytes, progress: progress)
        do {
            try await transfer.fetch(from: url, resumeData: resumeData, configuration: configuration)
        } catch {
            if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                try? data.write(to: resumeFile, options: .atomic)
            }
            throw error
        }
        update(.verifying)
        try Self.verify(temporary, expected: file, name: destination.lastPathComponent)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    fileprivate static func checkResponse(_ response: URLResponse?) throws {
        guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode),
              let url = response.url, webURL(url.absoluteString) != nil else {
            let code = (response as? HTTPURLResponse)?.statusCode
            throw MachineDownloadError.message(code.map { "The download server returned HTTP \($0)." } ?? "The download server did not respond.")
        }
    }

    private static func verify(_ url: URL, expected: File, name: String) throws {
        let metadata = try url.resourceValues(forKeys: [.fileSizeKey])
        guard metadata.fileSize.map(Int64.init) == expected.bytes else {
            throw MachineDownloadError.message("The size of \(name) did not match the manifest.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        if name == "windows11.hvsparse" {
            guard let header = try handle.read(upToCount: 16), header.count == 16,
                  header.prefix(8) == Data("HVSPARSE".utf8),
                  header.suffix(8).withUnsafeBytes({ $0.loadUnaligned(as: UInt64.self).littleEndian }) >= 64 << 20 else {
                throw MachineDownloadError.message("The downloaded file is not a WindowsiOS sparse disk.")
            }
            try handle.seek(toOffset: 0)
        }
        var digest = SHA256()
        while let block = try handle.read(upToCount: 1024 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            digest.update(data: block)
        }
        guard hex(digest.finalize()) == expected.sha256.lowercased() else {
            throw MachineDownloadError.message("Checksum verification failed for \(name).")
        }
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

private class HTTPSOnly: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let secure = request.url.flatMap { LocalMachineDownload.webURL($0.absoluteString) } != nil
        completionHandler(secure ? request : nil)
    }
}

private final class FileTransfer: HTTPSOnly, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let expectedBytes: Int64
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<Void, Error>?
    private var canceled = false
    // URLSession delivers download callbacks on its serial delegate queue.
    private var lastReported: Int64 = 0
    private var result: Result<Void, Error>?

    init(destination: URL, expectedBytes: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.destination = destination
        self.expectedBytes = expectedBytes
        self.progress = progress
    }

    func fetch(from url: URL, resumeData: Data?, configuration: URLSessionConfiguration) async throws {
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let task = resumeData.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
                lock.withLock {
                    self.task = task
                    self.continuation = continuation
                    if canceled { task.cancel() } else { task.resume() }
                }
            }
        } onCancel: {
            self.lock.withLock {
                self.canceled = true
                self.task?.cancel()
            }
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > expectedBytes || totalBytesExpectedToWrite > expectedBytes {
            result = .failure(MachineDownloadError.message("The server sent more data than listed in the manifest."))
            downloadTask.cancel()
        } else if totalBytesWritten - lastReported >= 2_097_152 || totalBytesWritten == expectedBytes {
            lastReported = totalBytesWritten
            progress(totalBytesWritten)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard result == nil else { return }
        result = Result {
            try LocalMachineDownload.checkResponse(downloadTask.response)
            try FileManager.default.moveItem(at: location, to: destination)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let callback = lock.withLock {
            let callback = continuation
            continuation = nil
            self.task = nil
            return callback
        }
        let outcome = result ?? .failure(error ?? MachineDownloadError.message("The download did not complete."))
        callback?.resume(with: outcome)
    }
}

enum MachineDownloadError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}
