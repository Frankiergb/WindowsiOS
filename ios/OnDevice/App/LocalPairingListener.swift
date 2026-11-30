// SPDX-License-Identifier: GPL-2.0-or-later
import Darwin
import Foundation
import idevice

// The pairing queue owns the host handle and both sockets. Cancellation only
// shuts down the connected socket while its descriptor is protected by the lock.
final class LocalPairingListener: @unchecked Sendable {
    static let name = "Windows iOS"
    static let serviceType = "_remotepairing-pairable-host._tcp."

    let serviceID: String
    let txtRecord: Data
    let port: UInt16

    private let host: OpaquePointer
    private let socket: Int32
    private let lock = NSLock()
    private var cancelled = false
    private var peerSocket: Int32 = -1
    private let onPIN: @Sendable (String) -> Void

    init(onPIN: @escaping @Sendable (String) -> Void) throws {
        var host: OpaquePointer?
        var id: UnsafeMutablePointer<CChar>?
        var bytes: UnsafeMutablePointer<UInt8>?
        var count: UInt = 0
        defer {
            pairable_host_free(host)
            idevice_string_free(id)
            idevice_data_free(bytes, count)
        }
        let error = Self.name.withCString {
            pairable_host_prepare($0, nil, false, &host, &id, &bytes, &count, nil)
        }
        try Self.check(error)
        guard let preparedHost = host, let id, let bytes,
              let metadata = try PropertyListSerialization.propertyList(
                from: Data(bytes: bytes, count: Int(count)), format: nil
              ) as? [String: Any] else {
            throw SetupError.message("Pairing could not publish its local service.")
        }
        let records = metadata.compactMapValues { value -> Data? in
            if let data = value as? Data { return data }
            if let string = value as? String { return Data(string.utf8) }
            if let number = value as? NSNumber { return Data(number.stringValue.utf8) }
            return nil
        }
        let (fd, port) = try Self.openSocket()
        self.host = preparedHost
        self.socket = fd
        self.port = port
        self.serviceID = String(cString: id)
        self.txtRecord = NetService.data(fromTXTRecord: records)
        self.onPIN = onPIN
        host = nil
    }

    deinit {
        Darwin.close(socket)
        pairable_host_free(host)
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if peerSocket >= 0 {
                Darwin.shutdown(peerSocket, SHUT_RDWR)
            }
        }
    }

    func receivePairing() throws -> Data {
        let peer = try acceptLocalConnection()
        defer {
            lock.withLock {
                peerSocket = -1
                Darwin.close(peer)
            }
        }
        let canPair = lock.withLock {
            peerSocket = peer
            return !cancelled
        }
        guard canPair else { throw CancellationError() }

        var file: OpaquePointer?
        defer { rp_pairing_file_free(file) }
        try Self.check(pairable_host_accept_fd(host, peer, { pin, context in
            guard let pin, let context else { return }
            let session = Unmanaged<LocalPairingListener>.fromOpaque(context).takeUnretainedValue()
            session.onPIN(String(cString: pin))
        }, Unmanaged.passUnretained(self).toOpaque(), nil, &file))

        guard let file else { throw SetupError.message("iOS did not return a pairing record.") }
        var bytes: UnsafeMutablePointer<UInt8>?
        var count: UInt = 0
        defer { idevice_data_free(bytes, count) }
        try Self.check(rp_pairing_file_to_bytes(file, &bytes, &count))
        guard let bytes, count > 0 else { throw SetupError.message("The pairing record is empty.") }
        return Data(bytes: bytes, count: Int(count))
    }

    private func acceptLocalConnection() throws -> Int32 {
        var descriptor = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
        while !lock.withLock({ cancelled }) {
            let ready = Darwin.poll(&descriptor, 1, 200)
            if ready < 0 && errno != EINTR { throw Self.socketError() }
            if ready <= 0 { continue }

            var peer = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let fd = withUnsafeMutablePointer(to: &peer) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(socket, $0, &length) }
            }
            if fd < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                throw Self.socketError()
            }

            // The system's Settings app connects from this iPhone's own address.
            if let local = Self.localAddress(fd), peer.sin_addr.s_addr == local.sin_addr.s_addr {
                return fd
            }
            Darwin.close(fd)
        }
        throw CancellationError()
    }

    private static func openSocket() throws -> (Int32, UInt16) {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { throw socketError() }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 4) == 0, Darwin.fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              let local = localAddress(fd) else {
            let error = socketError()
            Darwin.close(fd)
            throw error
        }
        return (fd, UInt16(bigEndian: local.sin_port))
    }

    private static func localAddress(_ fd: Int32) -> sockaddr_in? {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(fd, $0, &length) }
        }
        return result == 0 && address.sin_family == sa_family_t(AF_INET) ? address : nil
    }

    private static func socketError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func check(_ error: UnsafeMutablePointer<IdeviceFfiError>?) throws {
        guard let error else { return }
        defer { idevice_error_free(error) }
        throw SetupError.message("Pairing rejected the connection (\(error.pointee.code)). Try again from Developer Mode.")
    }
}
