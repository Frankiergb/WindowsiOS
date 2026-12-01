// SPDX-License-Identifier: GPL-2.0-or-later
import AppIntents
import Darwin
import SwiftUI
import UniformTypeIdentifiers

enum LocalSharedFiles {
    static let guestPage = "http://10.0.2.4/.henge/files"

    static var directory: URL {
        URL.documentsDirectory.appendingPathComponent("Shared", isDirectory: true)
    }

    static func files() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles
        )) ?? []
        return urls.filter {
            guard let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink != true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func receive(_ source: URL, named name: String? = nil) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try store(named: name ?? source.lastPathComponent) { staging in
            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges,
                                           error: &coordinationError) { url in
                do {
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true else {
                        throw CocoaError(.fileReadUnsupportedScheme)
                    }
                    try FileManager.default.copyItem(at: url, to: staging)
                } catch { copyError = error }
            }
            if let coordinationError { throw coordinationError }
            if let copyError { throw copyError }
        }
    }

    static func store(named name: String, write: (URL) throws -> Void) throws {
        let filename = (name as NSString).lastPathComponent
        guard !filename.isEmpty, !filename.hasPrefix("."), !filename.contains("\\") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(".henge-put-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: staging) }
        try write(staging)

        let stem = (filename as NSString).deletingPathExtension
        let suffix = (filename as NSString).pathExtension
        for copy in 1...1_000 {
            let candidate = copy == 1 ? filename : "\(stem) (\(copy))" + (suffix.isEmpty ? "" : ".\(suffix)")
            let url = directory.appendingPathComponent(candidate)
            if renameatx_np(AT_FDCWD, staging.path, AT_FDCWD, url.path, UInt32(RENAME_EXCL)) == 0 { return }
            if errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

struct SendFilesToWindowsIntent: AppIntent {
    static var title: LocalizedStringResource = "Send Files to Windows"
    static var description = IntentDescription("Copy files into the Windows iOS shared folder.")

    @Parameter(title: "Files") var files: [IntentFile]

    func perform() async throws -> some IntentResult & ProvidesDialog {
        for file in files {
            if let url = file.fileURL {
                try LocalSharedFiles.receive(url, named: file.filename)
            } else {
                try LocalSharedFiles.store(named: file.filename) { try file.data.write(to: $0) }
            }
        }
        return .result(dialog: "Files are ready in Windows Shared Files.")
    }
}

struct LocalSharedFilesView: View {
    @State private var importing = false
    @State private var isCopying = false
    @State private var error: String?
    var openGuestFolder: (() -> Void)?

    var body: some View {
        LocalSettingsPage(title: "Shared Files") {
            LocalSettingsCard {
                Button { importing = true } label: {
                    LocalSettingsRow(title: "Add from Files", symbol: "plus", indicator: "chevron.right")
                }
                .disabled(isCopying)
                if let openGuestFolder {
                    LocalSettingsDivider()
                    Button(action: openGuestFolder) {
                        LocalSettingsRow(title: "Open in Windows", symbol: "display", indicator: "arrow.up.forward")
                    }
                }
            }

            if isCopying { ProgressView("Copying files…").padding(.horizontal, 4) }
            if let error { Text(error).font(.subheadline).foregroundStyle(.red) }

            TimelineView(.periodic(from: .now, by: 2)) { _ in
                let files = LocalSharedFiles.files()
                LocalSettingsCard(title: "Available Files") {
                    if files.isEmpty {
                        LocalSettingsRow(title: "No shared files yet", symbol: "folder",
                                         detail: "Add from Files or send a file from Windows.")
                    } else {
                        ForEach(files, id: \.self) { url in
                            if url != files.first { LocalSettingsDivider() }
                            ShareLink(item: url) {
                                LocalSettingsRow(title: url.lastPathComponent, symbol: "doc",
                                                 detail: size(of: url), indicator: "square.and.arrow.up")
                            }
                            .accessibilityHint("Share or save to Files")
                        }
                    }
                }
            }

            LocalSettingsCard {
                DisclosureGroup {
                    Text("In Shortcuts, add Send Files to Windows. Set Files to Shortcut Input, then turn on Show in Share Sheet in the shortcut’s details.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 10)
                } label: {
                    Label("Set Up the iOS Share Sheet", systemImage: "square.and.arrow.up")
                        .font(.body.weight(.medium))
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
            }
        }
        .buttonStyle(.plain)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            isCopying = true
            error = nil
            Task {
                defer { isCopying = false }
                do {
                    let urls = try result.get()
                    try await Task.detached(priority: .userInitiated) {
                        for url in urls { try LocalSharedFiles.receive(url) }
                    }.value
                } catch { self.error = error.localizedDescription }
            }
        }
    }
    private func size(of url: URL) -> String? {
        guard let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

}
