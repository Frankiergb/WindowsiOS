// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

@objc protocol WindowsiOSJITService {
    func enableJIT(pairingData: Data, reply: @escaping (String?) -> Void)
}

@objc protocol WindowsiOSJITClient {
    func updateJITStatus(_ status: String)
    func debuggerDidAttach()
}
