// SPDX-License-Identifier: GPL-2.0-or-later
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LocalMachine: Identifiable {
    let id: String
    let name: String
}

struct MachineRestorePoint: Codable, Identifiable {
    let id: UUID
    let date: Date
}

enum LocalMachineLibrary {
    static let selectionKey = "windows.vm.machineID"
    static let defaultID = "Win11"
    static var root: URL { URL.documentsDirectory.appendingPathComponent("Machines", isDirectory: true) }

    static func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    static func machine(_ id: String) -> LocalMachine {
        let name = try? String(contentsOf: folder(id).appendingPathComponent(".name"), encoding: .utf8)
        return LocalMachine(id: id, name: name ?? (id == defaultID ? "Windows 11" : "Windows"))
    }

    static func machines() -> [LocalMachine] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return [machine(defaultID)] + names.filter { UUID(uuidString: $0) != nil }
            .map(machine).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func create(_ name: String, duplicating source: String? = nil) throws -> LocalMachine {
        let id = UUID().uuidString
        let staging = root.appendingPathComponent(".new-\(id)", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }
        if let source { try copyImage(from: diskFolder(source), to: staging) }
        try Data(name.utf8).write(to: staging.appendingPathComponent(".name"), options: .atomic)
        try files.moveItem(at: staging, to: folder(id))
        if let source {
            UserDefaults.standard.set(UserDefaults.standard.bool(forKey: displayKey(source)), forKey: displayKey(id))
        }
        return LocalMachine(id: id, name: name)
    }

    static func diskFolder(_ id: String) -> URL {
        let machine = folder(id)
        if id == defaultID,
           !FileManager.default.fileExists(atPath: machine.appendingPathComponent("code.fd").path),
           FileManager.default.fileExists(atPath: URL.documentsDirectory.appendingPathComponent("code.fd").path) {
            return .documentsDirectory
        }
        return machine
    }

    private static func imageFiles(in directory: URL) -> [URL] {
        ["code.fd", "vars.fd", "windows11.img", "windows11.hvsparse"].map {
            directory.appendingPathComponent($0)
        }.filter {
            guard let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink != true
        }
    }

    static func displayKey(_ id: String) -> String {
        id == defaultID ? "windows.vm.virtualDisplay" : "windows.vm.virtualDisplay.\(id)"
    }

    static func size(_ id: String) -> Int64 {
        imageFiles(in: diskFolder(id)).reduce(0) { total, url in
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
            return total + Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
    }

    private static func backupFolder(_ id: String) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("RestorePoints/\(id)", isDirectory: true)
    }

    static func restorePoints(_ id: String) -> [MachineRestorePoint] {
        let root = backupFolder(id)
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return folders.compactMap { folder in
            guard let uuid = UUID(uuidString: folder),
                  let data = try? Data(contentsOf: root.appendingPathComponent(folder).appendingPathComponent("point.json")),
                  let point = try? JSONDecoder().decode(MachineRestorePoint.self, from: data),
                  point.id == uuid else { return nil }
            return point
        }.sorted { $0.date > $1.date }
    }

    private static func copyImage(from source: URL, to destination: URL) throws {
        let files = imageFiles(in: source)
        let names = Set(files.map(\.lastPathComponent))
        guard names.contains("code.fd"), names.contains("vars.fd"),
              names.contains("windows11.img") || names.contains("windows11.hvsparse") else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        for file in files {
            let target = destination.appendingPathComponent(file.lastPathComponent)
            if clonefile(file.path, target.path, 0) != 0 {
                try FileManager.default.copyItem(at: file, to: target)
            }
        }
    }

    static func backup(_ id: String) throws {
        let point = MachineRestorePoint(id: UUID(), date: .now)
        let parent = backupFolder(id)
        let staging = parent.appendingPathComponent(".\(point.id.uuidString)", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }
        try copyImage(from: diskFolder(id), to: staging)
        try JSONEncoder().encode(point).write(to: staging.appendingPathComponent("point.json"), options: .atomic)
        try files.moveItem(at: staging, to: parent.appendingPathComponent(point.id.uuidString))
    }

    static func restore(_ point: MachineRestorePoint, machine id: String) throws {
        let files = FileManager.default
        let staging = root.appendingPathComponent(".restore-\(UUID().uuidString)", isDirectory: true)
        let destination = folder(id)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }
        try copyImage(from: pointFolder(point, machine: id), to: staging)
        try Data(machine(id).name.utf8).write(to: staging.appendingPathComponent(".name"), options: .atomic)
        if files.fileExists(atPath: destination.path) {
            let managed: Set<String> = ["code.fd", "vars.fd", "windows11.img", "windows11.hvsparse", ".name"]
            for item in try files.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
                    where !managed.contains(item.lastPathComponent) {
                let target = staging.appendingPathComponent(item.lastPathComponent)
                if clonefile(item.path, target.path, UInt32(CLONE_NOFOLLOW)) != 0 {
                    try files.copyItem(at: item, to: target)
                }
            }
            guard renameatx_np(AT_FDCWD, staging.path, AT_FDCWD, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            try files.moveItem(at: staging, to: destination)
        }
    }

    private static func pointFolder(_ point: MachineRestorePoint, machine id: String) -> URL {
        backupFolder(id).appendingPathComponent(point.id.uuidString, isDirectory: true)
    }

    static func delete(_ point: MachineRestorePoint, machine id: String) throws {
        try FileManager.default.removeItem(at: pointFolder(point, machine: id))
    }

    static func export(_ point: MachineRestorePoint, machine id: String, to folder: URL) throws {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let timestamp = point.date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "-")
        let source = pointFolder(point, machine: id)
        let name = "Windows Backup \(timestamp) \(point.id.uuidString.prefix(8))"
        var coordinationError: NSError?
        var exportError: Error?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: .forMerging, error: &coordinationError) { url in
            let files = FileManager.default
            let staging = url.appendingPathComponent(".Windows-Backup-\(UUID().uuidString)", isDirectory: true)
            do {
                try files.createDirectory(at: staging, withIntermediateDirectories: false)
                defer { try? files.removeItem(at: staging) }
                try copyImage(from: source, to: staging)
                try files.moveItem(at: staging, to: url.appendingPathComponent(name, isDirectory: true))
            } catch { exportError = error }
        }
        if let coordinationError { throw coordinationError }
        if let exportError { throw exportError }
    }
}

struct LocalMachineLibraryView: View {
    @ObservedObject var vm: VMViewModel
    @State private var machines: [LocalMachine] = []
    @State private var sizes: [String: Int64] = [:]
    @State private var points: [MachineRestorePoint] = []
    @State private var newName = ""
    @State private var adding = false
    @State private var duplicating = false
    @State private var choosingBackupDestination = false
    @State private var exporting: MachineRestorePoint?
    @State private var notice: String?
    @State private var pendingPoint: MachineRestorePoint?
    @State private var deleting = false
    @State private var error: String?

    var body: some View {
        LocalSettingsPage(title: "Windows Machines", disablesDone: vm.isWorkingOnLocalMachineLibrary) {
            LocalSettingsCard(title: "Machines") {
                ForEach(machines) { machine in
                    let selected = vm.selectedLocalMachineID == machine.id
                    let bytes = sizes[machine.id] ?? 0
                    Button {
                        vm.selectLocalMachine(machine.id)
                        refresh()
                    } label: {
                        LocalSettingsRow(title: machine.name, symbol: "display",
                                         detail: bytes == 0 ? "Awaiting Windows files" : nil,
                                         value: bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : nil,
                                         indicator: selected ? "checkmark.circle.fill" : nil)
                    }
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .disabled(!vm.canManageLocalMachines)
                    LocalSettingsDivider()
                }
                Button {
                    duplicating = false
                    newName = ""
                    adding = true
                } label: {
                    LocalSettingsRow(title: "New Machine", symbol: "plus")
                }
                .disabled(!vm.canManageLocalMachines)
                LocalSettingsDivider()
                Button {
                    duplicating = true
                    newName = LocalMachineLibrary.machine(vm.selectedLocalMachineID).name + " Copy"
                    adding = true
                } label: {
                    LocalSettingsRow(title: "Duplicate Selected Machine", symbol: "plus.square.on.square")
                }
                .disabled(!vm.canManageLocalMachines || vm.needsLocalMachine)
            }
            LocalSettingsCard(title: "Restore Points",
                              footer: "Restore points save the selected machine’s disk and firmware. Export a point to Files for a portable backup.") {
                Button {
                    let id = vm.selectedLocalMachineID
                    run(success: "Restore point created.") { try LocalMachineLibrary.backup(id) }
                } label: {
                    LocalSettingsRow(title: "Create Restore Point", symbol: "clock.arrow.circlepath")
                }
                .disabled(!vm.canManageLocalMachines || vm.needsLocalMachine)
                ForEach(points) { point in
                    LocalSettingsDivider()
                    Menu {
                        Button("Restore", systemImage: "arrow.counterclockwise") {
                            deleting = false
                            pendingPoint = point
                        }
                        Button("Export Backup", systemImage: "square.and.arrow.up") {
                            exporting = point
                            choosingBackupDestination = true
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            deleting = true
                            pendingPoint = point
                        }
                    } label: {
                        LocalSettingsRow(title: point.date.formatted(date: .abbreviated, time: .shortened),
                                         symbol: "clock", indicator: "ellipsis")
                    }
                    .disabled(!vm.canManageLocalMachines)
                }
            }
            if vm.isVMRunning {
                Label("Shut down Windows to switch machines or manage restore points.", systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if vm.isWorkingOnLocalMachineLibrary { ProgressView("Working with Windows files…") }
            if let error { Text(error).font(.subheadline).foregroundStyle(.red) }
            if let notice { Text(notice).font(.subheadline).foregroundStyle(.secondary) }
        }
        .buttonStyle(.plain)
        .onAppear(perform: refresh)
        .fileImporter(isPresented: $choosingBackupDestination, allowedContentTypes: [.folder]) { result in
            guard let point = exporting else { return }
            exporting = nil
            do {
                let folder = try result.get()
                let id = vm.selectedLocalMachineID
                run(success: "Backup exported to Files.") {
                    try LocalMachineLibrary.export(point, machine: id, to: folder)
                }
            } catch { self.error = error.localizedDescription }
        }
        .alert(duplicating ? "Duplicate Windows Machine" : "New Windows Machine", isPresented: $adding) {
            TextField("Name", text: $newName)
            Button("Create") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                newName = ""
                guard !name.isEmpty, vm.canManageLocalMachines else { return }
                let source = duplicating ? vm.selectedLocalMachineID : nil
                vm.isWorkingOnLocalMachineLibrary = true
                error = nil
                notice = nil
                Task {
                    do {
                        let machine = try await Task.detached(priority: .userInitiated) {
                            try LocalMachineLibrary.create(String(name.prefix(80)), duplicating: source)
                        }.value
                        vm.isWorkingOnLocalMachineLibrary = false
                        vm.selectLocalMachine(machine.id)
                    } catch { self.error = error.localizedDescription }
                    vm.isWorkingOnLocalMachineLibrary = false
                    refresh()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(deleting ? "Delete this restore point?" : "Replace the current Windows disk with this restore point?",
                            isPresented: Binding(get: { pendingPoint != nil }, set: { if !$0 { pendingPoint = nil } }),
                            titleVisibility: .visible) {
            if let point = pendingPoint {
                Button(deleting ? "Delete Restore Point" : "Restore Windows", role: .destructive) {
                    let id = vm.selectedLocalMachineID
                    let remove = deleting
                    run(success: remove ? "Restore point deleted." : "Windows restored to the selected point.", restored: !remove) {
                        if remove { try LocalMachineLibrary.delete(point, machine: id) }
                        else { try LocalMachineLibrary.restore(point, machine: id) }
                    }
                }
            }
        }
        .interactiveDismissDisabled(vm.isWorkingOnLocalMachineLibrary)
    }

    private func refresh() {
        machines = LocalMachineLibrary.machines()
        sizes = Dictionary(uniqueKeysWithValues: machines.map { ($0.id, LocalMachineLibrary.size($0.id)) })
        points = LocalMachineLibrary.restorePoints(vm.selectedLocalMachineID)
    }

    private func run(success: String? = nil, restored: Bool = false, _ work: @escaping @Sendable () throws -> Void) {
        guard vm.canManageLocalMachines else { return }
        vm.isWorkingOnLocalMachineLibrary = true
        error = nil
        notice = nil
        Task {
            defer {
                vm.isWorkingOnLocalMachineLibrary = false
                vm.syncFromBridge()
                refresh()
            }
            do {
                try await Task.detached(priority: .userInitiated, operation: work).value
                if restored { vm.didRestoreLocalMachine() }
                notice = success
            }
            catch { self.error = error.localizedDescription }
        }
    }
}
