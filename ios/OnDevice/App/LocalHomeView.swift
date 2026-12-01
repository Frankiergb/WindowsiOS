// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UniformTypeIdentifiers

struct LocalHomeView: View {
    @ObservedObject var vm: VMViewModel
    @ObservedObject private var pairing = LocalDevicePairing.shared
    @AppStorage(LocalPerformanceProfile.key) private var performanceProfile = LocalPerformanceProfile.balanced.rawValue
    @AppStorage("windows.vm.largeTranslationCache") private var largerTranslationCache = false
    @AppStorage("windows.session.showsStats") private var showSessionStats = false
    @State private var showingControllerProfiles = false
    @State private var showingPerformance = false
    @State private var showingSharedFiles = false
    @State private var showingMachines = false
    @State private var showingWindows = false
    @State private var showingDownloadLink = false
    @State private var downloadLink = ""
    @State private var importing = false
    @State private var importKind: ImportKind = .machine

    private enum ImportKind { case machine, pairing }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    machineCard
                    toolsCard
                    developerConnection
                }
                .frame(maxWidth: 610)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemBackground))
            .navigationTitle("Windows iOS")
        }
        .tint(.primary)
        .onChange(of: vm.isVMRunning, initial: true) { _, running in
            if running { showingDownloadLink = false }
            showingWindows = running
        }
        .fullScreenCover(isPresented: $showingWindows) {
            WindowsGuestView(vm: vm)
        }
        .sheet(isPresented: $showingControllerProfiles) { LocalControllerProfilesView(vm: vm) }
        .sheet(isPresented: $showingPerformance) {
            LocalPerformanceView(canChangeProfile: vm.canManageLocalMachines)
        }
        .sheet(isPresented: $showingSharedFiles) { LocalSharedFilesView() }
        .sheet(isPresented: $showingMachines) { LocalMachineLibraryView(vm: vm) }
        .sheet(isPresented: $showingDownloadLink) { downloadSheet }
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: importKind == .machine ? [.folder] : [
                .propertyList, UTType(filenameExtension: "mobiledevicepairing") ?? .data
            ]
        ) { result in
            switch result {
            case .success(let url):
                if importKind == .machine { vm.importLocalMachine(url) }
                else { vm.importLocalPairingFile(url) }
            case .failure(let error):
                if importKind == .machine { vm.localMachineStatus = error.localizedDescription }
                else { vm.localSetupStatus = error.localizedDescription }
            }
        }
    }

    private var toolsCard: some View {
        LocalSettingsCard {
            Button { showingMachines = true } label: {
                LocalSettingsRow(title: "Windows Machines", symbol: "externaldrive", indicator: "chevron.right")
            }
            LocalSettingsDivider()
            Button { showingSharedFiles = true } label: {
                LocalSettingsRow(title: "Shared Files", symbol: "arrow.left.arrow.right", indicator: "chevron.right")
            }
            LocalSettingsDivider()
            Button { showingPerformance = true } label: {
                LocalSettingsRow(title: "Performance", symbol: "speedometer",
                                 value: (LocalPerformanceProfile(rawValue: performanceProfile) ?? .balanced).title,
                                 indicator: "chevron.right")
            }
            LocalSettingsDivider()
            Button { showingControllerProfiles = true } label: {
                LocalSettingsRow(title: "Controller Profiles", symbol: "gamecontroller", indicator: "chevron.right")
            }
            LocalSettingsDivider()
            Toggle(isOn: $showSessionStats) {
                Label("Show RAM and Thermal Status", systemImage: "gauge.with.dots.needle.33percent")
                    .labelStyle(.titleAndIcon)
                    .font(.body.weight(.medium))
            }
            .tint(.green)
            .padding(.horizontal, 23)
            .padding(.vertical, 14)
        }
        .buttonStyle(.plain)
    }

    private var machineCard: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                WindowsLogoMark(size: 25)
                    .frame(width: 54, height: 54)
                    .background(.blue.gradient, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(LocalMachineLibrary.machine(vm.selectedLocalMachineID).name).font(.title2.weight(.semibold))
                    Text("ARM64 virtual machine").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            if vm.isImportingLocalMachine {
                activity(vm.localMachineStatus, progress: vm.localMachineDownloadProgress)
                if let download = vm.localMachineDownloadTask {
                    Button("Cancel Download", role: .cancel, action: download.cancel).buttonStyle(.plain)
                }
            } else if vm.isUnpacking {
                activity(vm.vmStatusText, progress: vm.unpackProgress)
            } else if vm.isVMRunning {
                primaryButton("Open Windows", symbol: "display") { showingWindows = true }
                Label("Running", systemImage: "circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.green)
            } else if vm.needsLocalMachine {
                primaryButton("Download Windows", symbol: "arrow.down") {
                    if let url = vm.defaultLocalMachineURL { vm.downloadLocalMachine(from: url) }
                    else { showingDownloadLink = true }
                }
                Button {
                    choose(.machine)
                } label: {
                    Label("Import Windows Folder", systemImage: "folder")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
            } else {
                primaryButton("Start Windows", symbol: "play.fill", action: vm.startOrRetry)
                    .disabled(!vm.isJITLive || vm.localMachineNeedsRelaunch || vm.isWorkingOnLocalMachineLibrary)
                if vm.localMachineNeedsRelaunch {
                    Text("Reopen Windows iOS to start with this machine and performance profile.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if !vm.isJITLive {
                    Text("Enable JIT to start Windows.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if vm.vmStatusText != "Idle" {
                    Text(vm.vmStatusText).font(.footnote).foregroundStyle(.secondary)
                }
            }

            if !vm.isImportingLocalMachine && !vm.localMachineStatus.isEmpty {
                Text(vm.localMachineStatus).font(.footnote).foregroundStyle(.secondary)
            }

            if let controller = vm.gameControllerName {
                Label(controller, systemImage: "gamecontroller")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !vm.needsLocalMachine && !vm.isImportingLocalMachine {
                Toggle(isOn: Binding(get: { vm.localVirtualDisplay }, set: vm.setLocalVirtualDisplay)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("VirtIO Display")
                        Text("Requires the Windows Arm64 display driver.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(vm.isVMRunning || vm.isUnpacking)
                Toggle(isOn: $largerTranslationCache) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Larger Translation Cache")
                        Text(vm.translationCacheMiB == 0
                             ? "512 MB when enabled."
                             : "\(vm.translationCacheMiB) MB active. Reopen the app to apply changes.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(vm.isVMRunning || vm.isUnpacking || vm.localJITTask != nil)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30))
    }

    private var developerConnection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Developer Connection")
                .font(.title3)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)

            if pairing.isRunning {
                VStack(alignment: .leading, spacing: 12) {
                    Text(pairing.status).font(.subheadline)
                    if let pin = pairing.pin {
                        Text(pin)
                            .font(.title.monospacedDigit().weight(.semibold))
                            .privacySensitive()
                            .accessibilityLabel("Pairing code")
                            .accessibilityValue(pin)
                    } else {
                        ProgressView()
                    }
                    Button("Cancel Pairing", role: .cancel, action: pairing.cancel).buttonStyle(.glass)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30))
            }

            VStack(spacing: 0) {
                if JITHelperSession.isAvailable {
                    if #available(iOS 27.0, *) {
                        connectionRow("iphone.gen3", vm.hasLocalPairingFile ? "Pair Again" : "Pair This Device",
                                      subtitle: "Approve in Developer Mode", action: vm.pairThisDevice)
                            .disabled(pairing.isRunning || vm.localJITTask != nil || vm.isVMRunning)
                        rowDivider
                    }
                    connectionRow("bolt", vm.isJITLive ? "JIT Enabled" : "Enable JIT",
                                  subtitle: vm.isJITLive ? "Ready for this app session" : nil,
                                  indicator: vm.isJITLive ? "checkmark" : "chevron.right", action: vm.startLocalJIT)
                        .disabled(pairing.isRunning || vm.localJITTask != nil || vm.isJITLive)
                    rowDivider
                    connectionRow("doc", "Pairing Record", subtitle: vm.hasLocalPairingFile ? "Saved" : "Import from Files") {
                        choose(.pairing)
                    }
                    .disabled(pairing.isRunning || vm.localJITTask != nil || vm.isVMRunning)
                    #if !WINDOWSIOS_EMBEDDED_VPN
                    rowDivider
                    connectionRow("network", "Connect LocalDevVPN", indicator: "arrow.up.forward", action: vm.connectLocalDevVPN)
                        .disabled(pairing.isRunning || vm.localJITTask != nil)
                    #endif
                } else {
                    connectionRow("bolt", vm.isJITLive ? "JIT Enabled" : "Enable JIT with StikDebug",
                                  subtitle: vm.isJITLive ? "Ready for this app session" : "Set up StikDebug and connect your local VPN first.",
                                  indicator: vm.isJITLive ? "checkmark" : "arrow.up.forward", action: vm.startLocalJIT)
                        .disabled(vm.isJITLive)
                }
            }
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30))

            if vm.localJITTask != nil {
                activity(vm.localSetupStatus)
                    .padding(.horizontal, 5)
            } else if !pairing.isRunning {
                let status = pairing.status.isEmpty ? vm.localSetupStatus : pairing.status
                if !status.isEmpty {
                    Text(status).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 5)
                }
            }
        }
    }

    private var rowDivider: some View { Divider().padding(.leading, 64) }

    private func connectionRow(
        _ symbol: String, _ title: String, subtitle: String? = nil,
        indicator: String = "chevron.right", action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 15) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 29)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                Image(systemName: indicator)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func activity(_ title: String, progress: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let progress {
                ProgressView(value: progress)
                Text(title)
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(title)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private func primaryButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.glassProminent)
    }

    private func choose(_ kind: ImportKind) {
        importKind = kind
        importing = true
    }

    private var downloadSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Windows download link", text: $downloadLink)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("Use the link to a prepared Windows machine.")
                }
            }
            .navigationTitle("Download Windows")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingDownloadLink = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Download") {
                        guard let url = LocalMachineDownload.webURL(downloadLink) else { return }
                        showingDownloadLink = false
                        vm.downloadLocalMachine(from: url)
                    }
                    .disabled(LocalMachineDownload.webURL(downloadLink) == nil)
                }
            }
        }
    }
}
