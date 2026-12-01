// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

enum LocalPerformanceProfile: String, CaseIterable, Identifiable {
    case cooler, balanced, faster
    static let key = "windows.vm.performanceProfile"

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var detail: String {
        switch self {
        case .cooler: "2 virtual CPUs, up to 30 frames per second"
        case .balanced: "4 virtual CPUs, up to 45 frames per second"
        case .faster: "4 virtual CPUs, up to 60 frames per second"
        }
    }

    static var current: Self {
        UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .balanced
    }
}

struct LocalBenchmarkResult: Codable {
    let launchMilliseconds: Int
    let peakMemoryBytes: UInt64
    let startThermalState: Int
    let peakThermalState: Int
    let date: Date

    static func thermalName(_ state: Int) -> String {
        switch ProcessInfo.ThermalState(rawValue: state) {
        case .nominal: "Normal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        default: "Unknown"
        }
    }
}

struct LocalBenchmark {
    let directory = LocalSharedFiles.directory.appendingPathComponent(".windowsios-benchmark-\(UUID().uuidString)", isDirectory: true)
    var result: URL { directory.appendingPathComponent("result.txt") }
    var command: String {
        let address = "http://10.0.2.4/\(directory.lastPathComponent)/run.ps1"
        return #"powershell -NoProfile -Command "iex (curl.exe -fsS --noproxy 10.0.2.4 --max-time 8 \#(address) | Out-String)""#
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = #"""
        $ErrorActionPreference = 'Stop'
        $times = @()
        $resultFile = Join-Path $env:TEMP 'WindowsIOS-\#(directory.lastPathComponent).txt'
        try {
            foreach ($trial in 1..3) {
                $clock = [Diagnostics.Stopwatch]::StartNew()
                $process = Start-Process (Join-Path $env:windir 'System32\winver.exe') -PassThru
                try {
                    do {
                        Start-Sleep -Milliseconds 25
                        $process.Refresh()
                    } until ($process.HasExited -or $process.MainWindowHandle -ne 0 -or $clock.ElapsedMilliseconds -gt 8000)
                    if ($process.HasExited -or $process.MainWindowHandle -eq 0) { throw 'Launch timed out' }
                    $times += [int]$clock.ElapsedMilliseconds
                } finally {
                    if (!$process.HasExited) { Stop-Process -Id $process.Id -ErrorAction SilentlyContinue }
                }
                Start-Sleep -Milliseconds 250
            }
            $times | Set-Content -Encoding ASCII $resultFile
        } catch {
            'failed' | Set-Content -Encoding ASCII $resultFile
        }
        try {
            curl.exe -fsS --noproxy 10.0.2.4 --max-time 8 -T $resultFile 'http://10.0.2.4/\#(directory.lastPathComponent)/result.txt'
        } finally {
            Remove-Item $resultFile -ErrorAction SilentlyContinue
        }
        """#
        try script.write(to: directory.appendingPathComponent("run.ps1"), atomically: true, encoding: .utf8)
    }

    func cleanup() { try? FileManager.default.removeItem(at: directory) }

    @MainActor
    func measure(startThermal: Int) async throws -> LocalBenchmarkResult {
        let bridge = WinIOSBridge.shared
        var peakMemory = bridge.appMemoryFootprintBytes
        var peakThermal = startThermal
        for _ in 0..<45 {
            try Task.checkCancellation()
            guard bridge.isVMRunning else { throw CancellationError() }
            peakMemory = max(peakMemory, bridge.appMemoryFootprintBytes)
            peakThermal = max(peakThermal, ProcessInfo.processInfo.thermalState.rawValue)
            if let bytes = try? result.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= 64,
               let data = try? String(contentsOf: result, encoding: .ascii) {
                let times = data.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }.sorted()
                guard times.count == 3, times.allSatisfy({ $0 > 0 && $0 <= 9_000 }) else {
                    throw Failure.launch
                }
                return LocalBenchmarkResult(launchMilliseconds: times[1], peakMemoryBytes: peakMemory,
                                            startThermalState: startThermal, peakThermalState: peakThermal, date: .now)
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw Failure.timeout
    }

    enum Failure: LocalizedError {
        case timeout, launch
        var errorDescription: String? {
            switch self {
            case .timeout: "Windows did not return a result. Sign in to Windows, close any open dialogs, and try again."
            case .launch: "Windows could not open the benchmark app. Close any Windows version dialogs and try again."
            }
        }
    }
}

struct LocalPerformanceView: View {
    @AppStorage(LocalPerformanceProfile.key) private var profile = LocalPerformanceProfile.balanced.rawValue
    @AppStorage("windows.vm.benchmarkResults") private var stored = Data()
    var canChangeProfile: Bool
    var runBenchmark: (() -> Void)?

    var body: some View {
        LocalSettingsPage(title: "Performance") {
            LocalSettingsCard(
                title: "Performance Profile",
                footer: canChangeProfile
                    ? "Thermal limits and Low Power Mode can lower the frame rate."
                    : "Shut down Windows to change profiles."
            ) {
                ForEach(LocalPerformanceProfile.allCases) { item in
                    let selected = profile == item.rawValue
                    if item != LocalPerformanceProfile.allCases.first { LocalSettingsDivider() }
                    Button {
                        profile = item.rawValue
                    } label: {
                        LocalSettingsRow(title: item.title, symbol: symbol(for: item), detail: item.detail,
                                         indicator: selected ? "checkmark.circle.fill" : nil)
                    }
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .disabled(!canChangeProfile)
                }
            }

            if let runBenchmark {
                Button(action: runBenchmark) {
                    Label("Run Benchmark", systemImage: "stopwatch")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
            }

            LocalSettingsCard(
                title: "Benchmark Results",
                footer: "Compare results on the same Windows machine at a similar starting thermal state."
            ) {
                let results = (try? JSONDecoder().decode([String: LocalBenchmarkResult].self, from: stored)) ?? [:]
                ForEach(LocalPerformanceProfile.allCases) { item in
                    if item != LocalPerformanceProfile.allCases.first { LocalSettingsDivider() }
                    if let result = results[item.id] {
                        LocalSettingsRow(title: item.title, symbol: symbol(for: item),
                                         detail: "Peak RAM \(memory(result.peakMemoryBytes)) · Thermal \(LocalBenchmarkResult.thermalName(result.startThermalState)) → \(LocalBenchmarkResult.thermalName(result.peakThermalState))",
                                         value: "\(result.launchMilliseconds) ms")
                    } else {
                        LocalSettingsRow(title: item.title, symbol: symbol(for: item), detail: "No result yet")
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func symbol(for profile: LocalPerformanceProfile) -> String {
        switch profile {
        case .cooler: "leaf"
        case .balanced: "speedometer"
        case .faster: "bolt"
        }
    }

    private func memory(_ bytes: UInt64) -> String {
        bytes == 0 ? "Unavailable" : ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }

    static func save(_ result: LocalBenchmarkResult, profile: LocalPerformanceProfile) throws {
        let defaults = UserDefaults.standard
        let key = "windows.vm.benchmarkResults"
        let data = defaults.data(forKey: key) ?? Data()
        var results = (try? JSONDecoder().decode([String: LocalBenchmarkResult].self, from: data)) ?? [:]
        results[profile.id] = result
        defaults.set(try JSONEncoder().encode(results), forKey: key)
    }
}
