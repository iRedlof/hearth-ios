import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A tiny HTTP/1.1 server on 127.0.0.1 with an OS-picked port, for proving what a real transport
/// sends over the wire (Linux and macOS). One connection at a time (or, `concurrent`, each on its
/// own thread), `Connection: close`. It records the path of every request it receives, so a test
/// can see whether a redirect was followed.
final class LoopbackHTTPServer: @unchecked Sendable {
    struct Reply: Sendable {
        var status: Int
        var headers: [(String, String)] = []
        var body: String = ""
        /// Seconds to wait before answering (to hold a request in flight).
        var delay: TimeInterval = 0
        /// When set, the body is written one byte at a time, this many seconds apart.
        var trickle: TimeInterval?
        /// When set, sent as the body instead of `body` (binary, e.g. gzip).
        var bytes: [UInt8]?
        /// When true, nothing is ever sent: the request is held until the client hangs up (or the
        /// server stops), so only the client's own cancel can end the call.
        var holdUntilHangUp = false
    }

    let port: UInt16
    private let listener: Int32
    private let route: @Sendable (_ path: String, _ port: UInt16) -> Reply
    private let concurrent: Bool
    private let lock = NSLock()
    private var seen: [String] = []
    private var seenHeads: [String] = []
    private var seenBodies: [String] = []
    private var stopped = false
    private var whole = 0
    private let finished = DispatchSemaphore(value: 0)

    init(concurrent: Bool = false, route: @escaping @Sendable (_ path: String, _ port: UInt16) -> Reply) throws {
        signal(SIGPIPE, SIG_IGN)
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw LoopbackError("socket") }
        var addr = sockaddr_in()
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                bind(fd, address, length) == 0 && listen(fd, concurrent ? 128 : 8) == 0 && getsockname(fd, address, &length) == 0
            }
        }
        guard bound else { close(fd); throw LoopbackError("bind/listen") }
        listener = fd
        port = UInt16(bigEndian: addr.sin_port)
        self.route = route
        self.concurrent = concurrent
        Thread.detachNewThread { [self] in serve() }
    }

    /// Paths of the requests received so far, in order.
    var paths: [String] {
        lock.lock(); defer { lock.unlock() }
        return seen
    }

    /// The raw request line and header block of every request received so far, in order.
    var heads: [String] {
        lock.lock(); defer { lock.unlock() }
        return seenHeads
    }

    /// Replies whose every byte was sent so far (a trickle the client gave up on is not one).
    var wholeReplies: Int {
        lock.lock(); defer { lock.unlock() }
        return whole
    }

    /// The body of every request received so far, in order.
    var bodies: [String] {
        lock.lock(); defer { lock.unlock() }
        return seenBodies
    }

    func stop() {
        lock.lock(); stopped = true; lock.unlock()
        finished.wait()
    }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    private func serve() {
        defer { close(listener); finished.signal() }
        while !isStopped {
            var poller = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, 50) > 0 else { continue }
            let connection = accept(listener, nil, nil)
            guard connection >= 0 else { continue }
            Self.limitBlocking(connection)
            if concurrent {
                Thread.detachNewThread { [self] in handle(connection); close(connection) }
            } else {
                handle(connection)
                close(connection)
            }
        }
    }

    /// Seconds a read or write on an accepted connection may block, so a stuck client (one that
    /// connects and never sends, or never reads) cannot hang the server and the suite.
    static let socketTimeout = 2

    private static func limitBlocking(_ connection: Int32) {
        var limit = timeval()
        limit.tv_sec = socketTimeout
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &limit, size)
        setsockopt(connection, SOL_SOCKET, SO_SNDTIMEO, &limit, size)
    }

    private func handle(_ connection: Int32) {
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let headerEnd = Data("\r\n\r\n".utf8)
        var headerRange: Range<Data.Index>?
        while headerRange == nil {
            let count = read(connection, &buffer, buffer.count)
            guard count > 0 else { return }
            received.append(contentsOf: buffer[0..<count])
            headerRange = received.range(of: headerEnd)
        }
        guard let headerRange else { return }
        let head = String(decoding: received[..<headerRange.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let path = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let fields = lines.dropFirst().map { $0.lowercased() }
        if fields.contains("expect: 100-continue") { write(connection, "HTTP/1.1 100 Continue\r\n\r\n") }
        let expected = fields.first { $0.hasPrefix("content-length:") }
            .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
        var body = Data(received[headerRange.upperBound...])
        while body.count < expected {
            let count = read(connection, &buffer, buffer.count)
            guard count > 0 else { break }
            body.append(contentsOf: buffer[0..<count])
        }
        let bodyText = String(decoding: body, as: UTF8.self)
        lock.lock(); seen.append(path); seenHeads.append(head); seenBodies.append(bodyText); lock.unlock()

        let reply = route(path, port)
        if reply.holdUntilHangUp { waitForHangUp(connection); return }
        if reply.delay > 0 { Thread.sleep(forTimeInterval: reply.delay) }
        var text = "HTTP/1.1 \(reply.status) Test\r\n"
        for (name, value) in reply.headers { text += "\(name): \(value)\r\n" }
        if let bytes = reply.bytes {
            text += "Content-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
            if write(connection, text), write(connection, bytes: bytes) { countWhole() }
            return
        }
        text += "Content-Length: \(reply.body.utf8.count)\r\nConnection: close\r\n\r\n"
        guard let trickle = reply.trickle else {
            if write(connection, text + reply.body) { countWhole() }
            return
        }
        guard write(connection, text) else { return }
        for byte in reply.body {
            Thread.sleep(forTimeInterval: trickle)
            guard write(connection, String(byte)) else { return }
        }
        countWhole()
    }

    /// Returns once the client closed `connection` (EOF or an error) or the server is stopped.
    private func waitForHangUp(_ connection: Int32) {
        var byte: UInt8 = 0
        while !isStopped {
            var poller = pollfd(fd: connection, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, 50) > 0 else { continue }
            if read(connection, &byte, 1) <= 0 { return }
        }
    }

    private func countWhole() {
        lock.lock(); whole += 1; lock.unlock()
    }

    /// Send all of `text`; false once the peer has gone (or a send timed out).
    @discardableResult
    private func write(_ connection: Int32, _ text: String) -> Bool {
        write(connection, bytes: Array(text.utf8))
    }

    @discardableResult
    private func write(_ connection: Int32, bytes: [UInt8]) -> Bool {
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { send(connection, $0.baseAddress, $0.count, 0) }
            guard count > 0 else { return false }
            sent += count
        }
        return true
    }
}

extension LoopbackHTTPServer {
    /// Open a TCP connection to `port` that never sends anything (a stuck client).
    static func connectIdle(port: UInt16) throws -> Int32 {
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw LoopbackError("socket") }
        var addr = sockaddr_in()
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard connected else { close(fd); throw LoopbackError("connect") }
        return fd
    }

    static func closeIdle(_ fd: Int32) { close(fd) }
}

struct LoopbackError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
