// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit

struct WindowsGuestView: View {
    @ObservedObject var vm: VMViewModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("windows.session.fillsDisplay") private var fillsDisplay = true
    @AppStorage("windows.session.showsLaptopKeyboard") private var showsKeyboard = true
    @AppStorage("windows.session.showsStats") private var showSessionStats = false
    @State private var showingControllerProfiles = false
    @State private var showingPerformance = false
    @State private var benchmarkError: String?
    @State private var guestCommandStatus = ""
    @State private var showingSharedFiles = false
    @State private var showsControls = true
    @State private var zoomResetRequest = 0
    @State private var displayCommandTask: Task<Void, Never>?
    @State private var displayDriverSetupError: String?

    var body: some View {
        GeometryReader { geo in
            let safe = geo.safeAreaInsets
            let width = geo.size.width + safe.leading + safe.trailing
            let height = geo.size.height + safe.top + safe.bottom
            let externalDisplay = vm.hasExternalDisplay && vm.usesExternalDisplay
            let landscape = width > height
            let laptop = vm.postureMode == .laptop ||
                (vm.postureMode == .auto && vm.hingeStatusRaw == 2 && !landscape)
            let keyboardHeight = Self.keyboardHeight(for: geo.size.width)
            let lowerHeight = laptop ? panelHeight(
                height: height, landscape: landscape, keyboardHeight: keyboardHeight, bottomInset: safe.bottom
            ) : 0
            let displayHeight = height - safe.top - (landscape ? 0 : lowerHeight)

            ZStack(alignment: .topLeading) {
                Color.black
                MetalDisplayView(
                    trackpadMode: laptop ? .constant(false) : $vm.trackpadMode,
                    rightClickArmed: $vm.rightClickArmed,
                    keyboardVisible: $vm.systemKeyboardVisible,
                    fillsDisplay: fillsDisplay,
                    zoomResetRequest: zoomResetRequest,
                    framebufferSize: CGSize(width: Int(vm.fbWidth), height: Int(vm.fbHeight)),
                    onThreeFingerTap: { showsControls.toggle() }
                )
                .frame(width: geo.size.width, height: max(1, displayHeight))
                .opacity(externalDisplay ? 0 : 1)
                .allowsHitTesting(!externalDisplay)
                .accessibilityHidden(externalDisplay)
                .overlay(alignment: .topTrailing) {
                    if showSessionStats && vm.isVMRunning && displayCommandTask == nil {
                        SessionStatsBadge()
                            .padding(.horizontal, 12)
                            .padding(.top, 10)
                    }
                }
                .offset(x: safe.leading, y: safe.top)
                .accessibilityLabel("Windows display")

                if externalDisplay {
                    VStack(spacing: 0) {
                        Label("Windows is on the external display", systemImage: "display")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.top, max(safe.top, 10))
                        laptopPanel(height: max(1, height - safe.top - 20), keyboardHeight: keyboardHeight,
                                    safe: safe, overlaysDisplay: false)
                    }
                    .frame(width: width, height: height)
                } else if laptop {
                    laptopPanel(
                        height: lowerHeight, keyboardHeight: keyboardHeight, safe: safe, overlaysDisplay: landscape
                    )
                    .frame(width: width, height: lowerHeight)
                    .offset(y: height - lowerHeight)
                } else {
                    Group {
                        if showsControls {
                            HStack(spacing: 10) {
                                Button {
                                    showsKeyboard = true
                                    vm.postureMode = .laptop
                                } label: {
                                    controlIcon("keyboard", label: "Open Windows keyboard")
                                }
                                controlsMenu
                            }
                        } else {
                            Button { showsControls = true } label: {
                                controlIcon("ellipsis", label: "Show Windows controls")
                            }
                            .opacity(0.52)
                        }
                    }
                    .padding(.trailing, max(safe.trailing, 12) + 4)
                    .padding(.bottom, max(safe.bottom, 12) + 8)
                    .frame(width: width, height: height, alignment: .bottomTrailing)
                }

                HingeSensorView { status, angle in
                    vm.updateHinge(statusRaw: status, angleDegrees: angle, viewportSize: CGSize(width: width, height: height))
                }
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }
            .frame(width: width, height: height)
            .offset(x: -safe.leading, y: -safe.top)
        }
        .background { Color.black.ignoresSafeArea() }
        .ignoresSafeArea(.keyboard)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onDisappear {
            vm.systemKeyboardVisible = false
            displayCommandTask?.cancel()
        }
        .overlay(alignment: .top) {
            if displayCommandTask != nil {
                ProgressView(guestCommandStatus)
                    .padding(12)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top)
                    .allowsHitTesting(false)
            }
        }
        .alert("Display Driver Setup", isPresented: Binding(
            get: { displayDriverSetupError != nil },
            set: { if !$0 { displayDriverSetupError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(displayDriverSetupError ?? "")
        }
        .alert("Benchmark", isPresented: Binding(
            get: { benchmarkError != nil }, set: { if !$0 { benchmarkError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(benchmarkError ?? "")
        }
        .sheet(isPresented: $showingControllerProfiles) { LocalControllerProfilesView(vm: vm) }
        .sheet(isPresented: $showingPerformance) {
            LocalPerformanceView(canChangeProfile: false, runBenchmark: vm.usbKeyboardReady && displayCommandTask == nil ? {
                showingPerformance = false
                runBenchmark()
            } : nil)
        }
        .sheet(isPresented: $showingSharedFiles) {
            LocalSharedFilesView(openGuestFolder: vm.usbKeyboardReady && displayCommandTask == nil ? {
                showingSharedFiles = false
                sendDisplayCommand("msedge.exe " + LocalSharedFiles.guestPage, status: "Opening Shared Files…")
            } : nil)
        }
        .sheet(item: $vm.activeSafariURL) { item in
            SafariSheet(url: item.url).ignoresSafeArea()
        }
    }

    private static func keyboardHeight(for width: CGFloat) -> CGFloat {
        let row = min(max(width / 14.5 * 1.35, 24), 42)
        return (row * 5.68 + 25).rounded()
    }

    private func panelHeight(height: CGFloat, landscape: Bool, keyboardHeight: CGFloat, bottomInset: CGFloat) -> CGFloat {
        if landscape { return min((height * 0.62).rounded(), 270) }
        let half = (height / 2).rounded()
        if vm.hingeStatusRaw == 2 { return half }
        return min(half, keyboardHeight + 176 + bottomInset)
    }

    private func laptopPanel(height: CGFloat, keyboardHeight: CGFloat, safe: EdgeInsets, overlaysDisplay: Bool) -> some View {
        let bottom = max(safe.bottom, 10)
        let available = max(1, height - 52 - bottom)
        let trackpadHeight: CGFloat = overlaysDisplay ? 0 : 82
        let keys = min(keyboardHeight, max(1, available - trackpadHeight))
        return VStack(spacing: 8) {
            shortcutBar(overlaysDisplay: overlaysDisplay)
                .frame(height: 34)

            if showsKeyboard {
                LaptopDeckView(vm: vm, keyboardPanelOnly: true, switchPanel: { showsKeyboard = false })
                    .frame(height: keys)
            }
            if !showsKeyboard || !overlaysDisplay {
                HStack(spacing: 10) {
                    VStack(spacing: 6) {
                        Button(action: WinIOSBridge.shared.sendWindowsKey) {
                            controlIcon("square.grid.2x2", label: "Windows Start")
                        }
                        Button { PointerController.shared.clickAtCurrent(buttonMask: 2) } label: {
                            controlIcon("cursorarrow.click.2", label: "Right click")
                        }
                    }
                    TrackpadGlassRepresentable(
                        isTouching: .constant(false), cornerClickState: .constant(0)
                    )
                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityLabel("Windows trackpad")
                    VStack(spacing: 6) {
                        Menu {
                            Button("Copy") { shortcut(0x06) }
                            Button("Paste") { shortcut(0x19) }
                        } label: {
                            controlIcon("clipboard", label: "Windows clipboard")
                        }
                        controlsMenu
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.top, 10)
        .padding(.leading, max(safe.leading, 10))
        .padding(.trailing, max(safe.trailing, 10))
        .padding(.bottom, bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .background(Color(white: 0.11).opacity(overlaysDisplay ? 0.92 : 1))
    }

    private func shortcutBar(overlaysDisplay: Bool) -> some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    shortcutButton("Esc", action: WinIOSBridge.shared.sendEscape)
                    shortcutButton("Tab") { WinIOSBridge.shared.tapKeyHid(0x2b) }
                    shortcutButton("Alt Tab", action: WinIOSBridge.shared.sendAltTab)
                    shortcutButton("Undo", symbol: "arrow.uturn.backward") { shortcut(0x1d) }
                    shortcutButton("Redo", symbol: "arrow.uturn.forward") { shortcut(0x1c) }
                }
            }
            .scrollIndicators(.hidden)
            shortcutButton(showsKeyboard ? "Show Trackpad" : "Show Keyboard",
                           symbol: showsKeyboard ? "rectangle.and.hand.point.up.left" : "keyboard") {
                showsKeyboard.toggle()
            }
            if showsKeyboard && overlaysDisplay { controlsMenu }
            shortcutButton("Full Screen", symbol: "arrow.up.left.and.arrow.down.right") {
                vm.postureMode = .fullScreen
                showsControls = true
            }
        }
    }

    private var controlsMenu: some View {
        Menu {
            Picker("Layout", selection: $vm.postureMode) {
                Text("Automatic").tag(PostureMode.auto)
                Text("Full Screen").tag(PostureMode.fullScreen)
                Text("Laptop").tag(PostureMode.laptop)
            }
            if vm.hasExternalDisplay {
                Toggle("Use External Display", isOn: Binding(
                    get: { vm.usesExternalDisplay },
                    set: { WinIOSBridge.shared.usesExternalDisplay = $0 }
                ))
            }
            Toggle("Fill Screen", isOn: $fillsDisplay)
            Toggle("Show RAM and Thermal Status", isOn: $showSessionStats)
            Button("Reset Zoom", systemImage: "minus.magnifyingglass") { zoomResetRequest += 1 }
            Toggle("Trackpad on Display", isOn: $vm.trackpadMode)
            Button("iOS Keyboard", systemImage: "keyboard") { vm.systemKeyboardVisible.toggle() }
            Button("Controller Profiles", systemImage: "gamecontroller") { showingControllerProfiles = true }
            Button("Performance", systemImage: "speedometer") { showingPerformance = true }
            Button("Shared Files", systemImage: "arrow.left.arrow.right") { showingSharedFiles = true }
            Button("Ctrl Alt Del", systemImage: "keyboard") { WinIOSBridge.shared.sendCtrlAltDel() }
            if vm.localVirtualDisplay {
                Button("Install Display Driver", systemImage: "display", action: installDisplayDriver)
                    .disabled(!vm.usbKeyboardReady || displayCommandTask != nil)
                Button("Use VirtIO Display Only", systemImage: "display") {
                    sendDisplayCommand("DisplaySwitch.exe /internal")
                }
                .disabled(!vm.usbKeyboardReady || displayCommandTask != nil)
            }
            Menu("Windows Shortcuts", systemImage: "square.grid.2x2") {
                Button("Start Menu", action: WinIOSBridge.shared.sendWindowsKey)
                Button("Edge", action: vm.launchGuestEdgeBrowser)
                Button("Paint", action: vm.launchGuestPaint)
                Button("Antigravity", action: vm.launchGuestAntigravity)
                Toggle("Open Guest Links in Safari", isOn: Binding(
                    get: { vm.useSafariForOAuth },
                    set: { enabled in if enabled != vm.useSafariForOAuth { vm.toggleOAuthBrowserMode() } }
                ))
            }
            Divider()
            Button("Hide Controls", systemImage: "rectangle.dashed") {
                vm.postureMode = .fullScreen
                showsControls = false
            }
            Button("Windows Power Button", systemImage: "power") { WinIOSBridge.shared.pressPowerButton() }
            Button("Back to Windows iOS", systemImage: "chevron.backward") {
                WinIOSBridge.shared.flushDisks()
                dismiss()
            }
        } label: {
            controlIcon("ellipsis", label: "Windows session options")
        }
        .menuStyle(.borderlessButton)
    }

    private func controlIcon(_ symbol: String, label: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            .background(.black.opacity(0.64), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.12)))
            .accessibilityLabel(label)
    }

    private func shortcutButton(_ label: String, symbol: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let symbol { Image(systemName: symbol) }
                else { Text(label) }
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 9)
            .frame(minWidth: 31, minHeight: 34)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
        }
        .accessibilityLabel(label)
    }

    private func shortcut(_ key: UInt8) {
        WinIOSBridge.shared.sendKeyCombo(withModifiers: [0xe0], key: key)
    }

    private func installDisplayDriver() {
        let driverFolder = URL.documentsDirectory.appending(path: "Shared/VirtioDisplay", directoryHint: .isDirectory)
        let driverFiles = ["viogpudo.inf", "viogpudo.cat", "viogpudo.sys"]
        guard driverFiles.allSatisfy({
            FileManager.default.isReadableFile(atPath: driverFolder.appending(path: $0).path)
        }) else {
            displayDriverSetupError = "Copy the Windows 11 Arm64 VirtIO driver files into Shared/VirtioDisplay in Files, then try again."
            return
        }

        let script = #"""
        @echo off
        setlocal
        set "driver_dir=%TEMP%\VirtioDisplay"
        mkdir "%driver_dir%" 2>nul
        for %%F in (viogpudo.inf viogpudo.cat viogpudo.sys) do (
            curl.exe -fsS --noproxy 10.0.2.4 --connect-timeout 4 --max-time 12 --retry 2 --retry-all-errors "http://10.0.2.4/VirtioDisplay/%%F" -o "%driver_dir%\%%F"
            if errorlevel 1 exit /b 1
        )
        pnputil /add-driver "%driver_dir%\viogpudo.inf" /install
        if errorlevel 1 exit /b %errorlevel%
        timeout /t 4 /nobreak >nul
        DisplaySwitch.exe /internal
        """#
        do {
            let setupURL = driverFolder.appending(path: "WindowsiOS-Setup.cmd")
            let contents = script.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n"
            try contents.write(to: setupURL, atomically: true, encoding: .utf8)
        } catch {
            displayDriverSetupError = error.localizedDescription
            return
        }

        sendDisplayCommand(
            #"cmd.exe /k curl.exe -fsS --noproxy 10.0.2.4 --connect-timeout 4 --max-time 12 --retry 2 --retry-all-errors http://10.0.2.4/VirtioDisplay/WindowsiOS-Setup.cmd -o "%TEMP%\VirtioDisplaySetup.cmd" && call "%TEMP%\VirtioDisplaySetup.cmd""#,
            asAdministrator: true
        )
    }

    private func runBenchmark() {
        guard displayCommandTask == nil else { return }
        let benchmark = LocalBenchmark()
        let profile = LocalPerformanceProfile.current
        guestCommandStatus = "Running Windows benchmark…"
        displayCommandTask = Task { @MainActor in
            defer {
                benchmark.cleanup()
                displayCommandTask = nil
            }
            do {
                try benchmark.prepare()
                try await performGuestCommand(benchmark.command)
                let result = try await benchmark.measure(startThermal: ProcessInfo.processInfo.thermalState.rawValue)
                try LocalPerformanceView.save(result, profile: profile)
                showingPerformance = true
            } catch is CancellationError {
                return
            } catch {
                benchmarkError = error.localizedDescription
            }
        }
    }

    private func sendDisplayCommand(_ command: String, asAdministrator: Bool = false,
                                    status: String = "Updating Windows display…") {
        guard displayCommandTask == nil else { return }
        guestCommandStatus = status
        displayCommandTask = Task { @MainActor in
            defer { displayCommandTask = nil }
            try? await performGuestCommand(command, asAdministrator: asAdministrator)
        }
    }

    private func performGuestCommand(_ command: String, asAdministrator: Bool = false) async throws {
        vm.systemKeyboardVisible = false
        // Let the session menu dismiss before opening the Windows Run dialog.
        try await Task.sleep(for: .milliseconds(400))
        let bridge = WinIOSBridge.shared
        guard bridge.isVMRunning else { throw CancellationError() }
        bridge.sendKeyCombo(withModifiers: [0xe3], key: 0x15) // Win+R
        try await Task.sleep(for: .seconds(2))
        guard bridge.isVMRunning else { throw CancellationError() }
        bridge.sendKeyCombo(withModifiers: [0xe0], key: 0x04) // Ctrl+A
        try await Task.sleep(for: .milliseconds(150))
        for character in command {
            guard bridge.isVMRunning, let (usage, shift) = MetalCanvasUIView.asciiToHID(character) else {
                throw CancellationError()
            }
            if shift {
                bridge.sendKeyCombo(withModifiers: [0xe1], key: usage)
            } else {
                bridge.tapKeyHid(usage)
            }
            try await Task.sleep(for: .milliseconds(90))
        }
        guard bridge.isVMRunning else { throw CancellationError() }
        if asAdministrator {
            bridge.sendKeyCombo(withModifiers: [0xe0, 0xe1], key: 0x28) // Ctrl+Shift+Enter
        } else {
            bridge.tapKeyHid(0x28)
        }
    }
}

private struct SessionStatsBadge: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let bytes = WinIOSBridge.shared.appMemoryFootprintBytes
            let memory = bytes == 0 ? "Unavailable" : ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
            HStack(spacing: 10) {
                Label("App RAM \(memory)", systemImage: "memorychip")
                Label(thermalDescription, systemImage: "thermometer.medium")
            }
            .font(.caption2.weight(.medium).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(0.82), in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("session.stats")
        }
        .allowsHitTesting(false)
    }

    private var thermalDescription: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "Thermal Normal"
        case .fair: "Thermal Fair"
        case .serious: "Thermal Serious"
        case .critical: "Thermal Critical"
        @unknown default: "Thermal Unknown"
        }
    }
}
