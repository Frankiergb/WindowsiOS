// SPDX-License-Identifier: GPL-2.0-or-later
import Metal
import SwiftUI
import UIKit

final class LocalExternalDisplayDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        controller.view = ExternalWindowsCanvas()
        window.rootViewController = controller
        self.window = window
        window.isHidden = false
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        if let canvas = window?.rootViewController?.view as? ExternalWindowsCanvas {
            WinIOSBridge.shared.unbindExternalMetalLayerIfCurrent(canvas.metalLayer)
        }
        window = nil
    }
}

private final class ExternalWindowsCanvas: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        metalLayer.device = MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.contentsGravity = .resizeAspect
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            resizeDrawable()
            WinIOSBridge.shared.bindExternalMetalLayer(metalLayer)
        } else {
            WinIOSBridge.shared.unbindExternalMetalLayerIfCurrent(metalLayer)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        resizeDrawable()
    }

    private func resizeDrawable() {
        guard let display = window?.windowScene?.screen, !bounds.isEmpty else { return }
        let scale = min(display.scale, 1920 / max(bounds.width, bounds.height))
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
    }
}

@available(iOS 27, *)
struct LocalExternalDisplayRegistration: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> RegistrationController { RegistrationController() }
    func updateUIViewController(_ controller: RegistrationController, context: Context) {}

    static func dismantleUIViewController(_ controller: RegistrationController, coordinator: ()) {
        controller.unregister()
    }

    final class RegistrationController: UIViewController {
        private var registration: UISceneAccessoryRegistration?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard registration == nil else { return }
            let configuration = UISceneConfiguration(name: "Windows External Display", sessionRole: .windowExternalDisplayNonInteractive)
            configuration.delegateClass = LocalExternalDisplayDelegate.self
            registration = registerSceneAccessory(.externalNonInteractive(sceneConfiguration: configuration))
        }

        func unregister() {
            if let registration { unregisterSceneAccessory(registration) }
            registration = nil
        }
    }
}
