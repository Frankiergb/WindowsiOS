// SPDX-License-Identifier: GPL-2.0-or-later
#if WINDOWSIOS_EMBEDDED_VPN
import Foundation
import NetworkExtension

@MainActor
enum LocalTunnel {
    static func connect() async throws {
        guard let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("WindowsiOSLocalTunnel.appex"),
              let providerID = Bundle(url: url)?.bundleIdentifier else {
            throw SetupError.message("The embedded VPN extension is missing.")
        }

        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        let savedManager = managers.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerID
        })
        let manager = savedManager ?? NETunnelProviderManager()
        if savedManager == nil {
            let configuration = NETunnelProviderProtocol()
            configuration.providerBundleIdentifier = providerID
            configuration.serverAddress = "10.7.0.1"
            manager.localizedDescription = "Windows iOS"
            manager.protocolConfiguration = configuration
        }

        if savedManager == nil || !manager.isEnabled {
            manager.isEnabled = true
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
        }
        let connection = manager.connection
        if connection.status == .connected { return }
        if connection.status != .connecting && connection.status != .reasserting {
            try connection.startVPNTunnel()
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while clock.now < deadline {
            if connection.status == .connected { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        if connection.status == .connected { return }
        throw SetupError.message("The local VPN did not connect. Check Settings → VPN and try again.")
    }
}
#endif
