// SPDX-License-Identifier: GPL-2.0-or-later
import BackgroundTasks
import Combine
import Foundation
import UIKit
import UserNotifications

@MainActor
final class LocalDevicePairing: NSObject, ObservableObject, @preconcurrency NetServiceDelegate {
    static let shared = LocalDevicePairing()

    @Published private(set) var isRunning = false
    @Published private(set) var status = ""
    @Published private(set) var pin: String?

    private let taskID = "\(Bundle.main.bundleIdentifier ?? "").pairing"
    private let notificationID = "windowsios.local-pairing"
    private var attempt: UUID?
    private var listener: LocalPairingListener?
    private var service: NetService?
    private var timeout: Task<Void, Never>?
    private var backgroundTask: BGContinuedProcessingTask?
    private var fallbackTask: UIBackgroundTaskIdentifier = .invalid
    private var onPaired: ((Data) throws -> Void)?

    private override init() {
        super.init()
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.backgroundTask = task
                task.progress.totalUnitCount = 3
                task.progress.completedUnitCount = self.pin == nil ? 1 : 2
                let attempt = self.attempt
                task.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self, self.attempt == attempt else { return }
                        self.finish("Pairing timed out. Try again.")
                    }
                }
                self.updateBackgroundTask()
            }
        }
    }

    func start(onPaired: @escaping (Data) throws -> Void) {
        guard !isRunning, #available(iOS 27.0, *) else { return }

        let attempt = UUID()
        let listener: LocalPairingListener
        do {
            listener = try LocalPairingListener { [weak self] pin in
                Task { @MainActor in
                    guard let self, self.attempt == attempt else { return }
                    self.showPIN(pin)
                }
            }
        } catch {
            status = error.localizedDescription
            return
        }

        self.listener = listener
        self.onPaired = onPaired
        self.attempt = attempt
        isRunning = true
        status = "Starting local pairing…"

        let service = NetService(
            domain: "local.", type: LocalPairingListener.serviceType, name: listener.serviceID,
            port: Int32(listener.port)
        )
        self.service = service
        service.delegate = self
        service.setTXTRecord(listener.txtRecord)
        service.publish()

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        timeout = Task {
            try? await Task.sleep(for: .seconds(300))
            guard !Task.isCancelled else { return }
            finish("Pairing timed out. Try again.")
        }
    }

    func netServiceDidPublish(_ sender: NetService) {
        guard sender === service, let listener, let attempt else { return }

        status = "In Settings → Privacy & Security → Developer Mode, tap Pair with Windows iOS."
        let request = BGContinuedProcessingTaskRequest(
            identifier: taskID, title: "Pair Windows iOS", subtitle: "Waiting for Developer Mode"
        )
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            fallbackTask = UIApplication.shared.beginBackgroundTask(withName: "Pair Windows iOS") { [weak self] in
                Task { @MainActor in
                    guard let self, self.attempt == attempt else { return }
                    self.finish("Return to Windows iOS and try pairing again.")
                }
            }
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try listener.receivePairing() }
            Task { @MainActor in
                guard self.listener === listener else { return }
                do {
                    try self.onPaired?(result.get())
                    self.finish("")
                } catch {
                    self.finish(error.localizedDescription)
                }
            }
        }
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        guard sender === service else { return }
        finish("Could not advertise pairing. Connect to Wi-Fi and allow Local Network access, then try again.")
    }

    func cancel() {
        guard isRunning else { return }
        finish("Pairing canceled.")
    }

    func clearStatus() {
        if !isRunning { status = "" }
    }

    private func showPIN(_ pin: String) {
        guard isRunning else { return }
        self.pin = pin
        status = "Enter this code in Developer Mode."
        updateBackgroundTask()
        let content = UNMutableNotificationContent()
        content.title = "Windows iOS pairing code"
        content.body = pin
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: notificationID, content: content, trigger: nil
        ))
    }

    private func updateBackgroundTask() {
        guard let task = backgroundTask, let pin else { return }
        task.progress.completedUnitCount = 2
        task.updateTitle("Windows iOS pairing code", subtitle: pin)
    }

    private func finish(_ status: String) {
        guard isRunning else { return }
        isRunning = false
        attempt = nil
        self.status = status
        pin = nil
        service?.stop()
        service = nil
        listener?.cancel()
        listener = nil
        onPaired = nil
        timeout?.cancel()
        timeout = nil
        if let backgroundTask {
            backgroundTask.progress.completedUnitCount = status.isEmpty ? 3 : 0
            backgroundTask.setTaskCompleted(success: status.isEmpty)
            self.backgroundTask = nil
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskID)
        }
        if fallbackTask != .invalid {
            UIApplication.shared.endBackgroundTask(fallbackTask)
            fallbackTask = .invalid
        }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [notificationID])
    }
}
