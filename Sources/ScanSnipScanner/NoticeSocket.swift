import Darwin
import Foundation

/// A UDP socket bound to a port on all interfaces, for the scanner's notices. Receives run on a queue of the
/// socket's own, polling in short slices so `close()` never closes the descriptor under a running `recvfrom`.
final class NoticeSocket: VENSNoticeListener, @unchecked Sendable {
    let port: UInt16
    private let fd: Int32
    private let queue = DispatchQueue(label: "scansnip.notices")
    private let closed = LockedBox(false)

    init(port: UInt16) throws {
        let descriptor = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { throw ScannerError.network("socket: errno \(errno)") }
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        var any = sockaddr_in()
        any.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        any.sin_family = sa_family_t(AF_INET)
        any.sin_port = port.bigEndian
        let bound = withUnsafePointer(to: &any) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let error = errno
            Darwin.close(descriptor)
            throw ScannerError.network(error == EADDRINUSE
                ? "UDP port \(port) is in use (is ScanSnap Home running?)" : "bind \(port): errno \(error)")
        }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        fd = descriptor
        self.port = UInt16(bigEndian: local.sin_port)
    }

    deinit {
        if !closed.value { Darwin.close(fd) }
    }

    func receive(timeout: Duration) async throws -> (bytes: [UInt8], sender: [UInt8])? {
        let deadline = ContinuousClock.now + timeout
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                while true {
                    if closed.value { return continuation.resume(throwing: ScannerError.connectionClosed("closed")) }
                    if let datagram = take() { return continuation.resume(returning: datagram) }
                    let left = deadline - ContinuousClock.now
                    if left <= .zero { return continuation.resume(returning: nil) }
                    var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    _ = poll(&descriptor, 1, Int32(min(100, max(1, left.timeInterval * 1000))))
                }
            }
        }
    }

    /// The next waiting datagram and its sender, or nil if none is waiting.
    private func take() -> (bytes: [UInt8], sender: [UInt8])? {
        var buffer = [UInt8](repeating: 0, count: 2048)
        var sender = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let count = buffer.withUnsafeMutableBytes { bytes in
            withUnsafeMutablePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, bytes.baseAddress, bytes.count, 0, $0, &length)
                }
            }
        }
        guard count > 0 else { return nil }
        return (Array(buffer.prefix(count)), UInt32(bigEndian: sender.sin_addr.s_addr).bytes)
    }

    func close() async {
        guard !closed.value else { return }
        closed.value = true
        // On the receive queue, so no poll or recvfrom is running on the descriptor when it closes.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [fd] in
                Darwin.close(fd)
                continuation.resume()
            }
        }
    }
}
