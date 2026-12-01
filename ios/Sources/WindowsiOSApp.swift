// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

@main
struct WindowsiOSApp: App {
    @StateObject private var viewModel = VMViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            root
                .onAppear {
                    viewModel.onAppBecameActive()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        viewModel.onAppBecameActive()
                    } else if newPhase == .background {
                        WinIOSBridge.shared.flushDisks()
                    }
                }
                #if WINDOWSIOS_ON_DEVICE
                .onOpenURL(perform: viewModel.handleLocalVPNReturn)
                #endif
        }
    }

    @ViewBuilder
    private var root: some View {
        #if WINDOWSIOS_ON_DEVICE
        LocalHomeView(vm: viewModel)
            .background(alignment: .topLeading) {
                if #available(iOS 27, *) {
                    LocalExternalDisplayRegistration()
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        #else
        SessionView(vm: viewModel).preferredColorScheme(.dark)
        #endif
    }
}
