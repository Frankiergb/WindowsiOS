// SPDX-License-Identifier: GPL-2.0-or-later
import ExtensionFoundation
import Foundation
import StikJIT

@main
struct JITExtension: AppExtension {
    var configuration: ConnectionHandler {
        ConnectionHandler { connection in
            connection.exportedInterface = NSXPCInterface(with: WindowsiOSJITService.self)
            connection.exportedObject = JITService()
            connection.remoteObjectInterface = NSXPCInterface(with: WindowsiOSJITClient.self)
            connection.activate()
            return true
        }
    }
}

private final class JITService: NSObject, WindowsiOSJITService {
    private static let queue = DispatchQueue(label: "WindowsiOS.JITHelper")

    func enableJIT(pairingData: Data, reply: @escaping (String?) -> Void) {
        guard let connection = NSXPCConnection.current(),
              let client = connection.remoteObjectProxy as? WindowsiOSJITClient,
              connection.processIdentifier > 0 else {
            reply("The helper could not identify WindowsiOS.")
            return
        }

        let hostPID = connection.processIdentifier
        Self.queue.async {
            do {
                try Self.enableJIT(for: hostPID, pairingData: pairingData, client: client)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    private static func enableJIT(for pid: Int32, pairingData: Data, client: WindowsiOSJITClient) throws {
        let files = FileManager.default
        let cache = try files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let temporaryFile = files.temporaryDirectory.appendingPathComponent("device-pairing.plist")
        defer { try? files.removeItem(at: temporaryFile) }
        try pairingData.write(to: temporaryFile, options: [.atomic, .completeFileProtection])

        guard let script = Bundle.main.url(forResource: "henge-jit", withExtension: "js") else {
            throw CocoaError(.fileNoSuchFile)
        }
        try StikJIT.enableJIT(
            targetPID: pid,
            pairingFile: temporaryFile,
            ddiPaths: .default(in: cache.appendingPathComponent("StikJIT", isDirectory: true)),
            script: .custom(script),
            forceScript: true,
            preparationProgress: { stage in
                switch stage {
                case .checkingReachability:
                    client.updateJITStatus("Connecting to this iPhone…")
                case .checkingDDI, .verifyingDDI:
                    client.updateJITStatus("Checking the Developer Disk Image…")
                case .downloadingDDI(_, let status):
                    client.updateJITStatus(status)
                case .mountingDDI:
                    client.updateJITStatus("Mounting the Developer Disk Image…")
                case .ready:
                    client.updateJITStatus("Attaching the debugger…")
                }
            },
            progress: { message in
                // The bundled script reports the reply before it resumes the host process.
                let prefix = "attach_response = "
                guard message.hasPrefix(prefix) else { return }
                let response = message.dropFirst(prefix.count)
                if response == "OK" || response.hasPrefix("T") || response.hasPrefix("S") {
                    client.debuggerDidAttach()
                }
            }
        )
    }
}
