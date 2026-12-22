#if canImport(Darwin)
import Darwin
import Foundation
import Testing
@testable import HearthCore

/// QA-41: does URLSession ever send a command twice by itself? Apple says it may retry a request
/// whose connection was lost only when its method is idempotent (Technical Q&A QA1941), so a POST
/// must never be, and a DELETE (ChargePoint's Leave) may be. Measured here on the app's own
/// transports against a loopback server that takes the whole request and then drops the connection:
/// every garage, lock, alarm, script and Hearth Brain command is `HaClient`'s POST, and the phone's
/// own ChargePoint commands go through `CpURLSessionTransport`.
@Suite("A command whose connection drops is sent once", .serialized)
struct URLSessionResendTests {
    /// What the measured call does after the drop: long enough for a late re-send to arrive.
    private static let settle: Duration = .milliseconds(1500)

    private func client(_ server: DroppingServer) -> HaClient {
        HaClient(HaConfig(baseUrl: "http://127.0.0.1:\(server.port)", token: "test", entityId: ""))
    }

    @Test("Home Assistant POST, a new connection dropped after the request", arguments: DroppingServer.Drop.allCases)
    func newConnectionPost(_ drop: DroppingServer.Drop) async throws {
        let server = try DroppingServer(drop: drop, answersFirst: 0)
        defer { server.stop() }
        await #expect(throws: URLError.self) {
            try await client(server).callService(domain: "script", service: "turn_on", entityId: "script.test")
        }
        try await Task.sleep(for: Self.settle)
        #expect(server.received == ["POST"])
    }

    @Test("Home Assistant POST, a reused connection dropped after the request", arguments: DroppingServer.Drop.allCases)
    func reusedConnectionPost(_ drop: DroppingServer.Drop) async throws {
        let server = try DroppingServer(drop: drop, answersFirst: 1)
        defer { server.stop() }
        // The preflight read, answered on a connection that is then kept open, as before each command.
        _ = try await client(server).stateJson("script.test")
        await #expect(throws: URLError.self) {
            try await client(server).callService(domain: "cover", service: "open_cover", entityId: "cover.test")
        }
        try await Task.sleep(for: Self.settle)
        #expect(server.received == ["GET", "POST"])
        #expect(server.connections == 1, "the POST must have gone out on the reused connection")
    }

    @Test("ChargePoint commands, dropped after the request", arguments: ["POST", "DELETE"], DroppingServer.Drop.allCases)
    func chargePoint(_ method: String, _ drop: DroppingServer.Drop) async throws {
        let server = try DroppingServer(drop: drop, answersFirst: 0)
        defer { server.stop() }
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(server.port)/waitlist")))
        request.httpMethod = method
        if method == "POST" { request.httpBody = Data("{}".utf8) }
        let prepared = try CpURLSessionTransport().prepare(request)
        prepared.start()
        await #expect(throws: URLError.self) { _ = try await prepared.response() }
        try await Task.sleep(for: Self.settle)
        #expect(server.received == [method])
    }

    /// The control: the same server does see URLSession's own retry of a read, so a count of one
    /// above is a POST not re-sent, never a server that can't tell.
    @Test("The server sees a retry when URLSession makes one (GET, reused connection)")
    func controlSeesGetRetry() async throws {
        let server = try DroppingServer(drop: .close, answersFirst: 1)
        defer { server.stop() }
        _ = try await client(server).stateJson("script.first")
        // Retried or not, the read's own result is not what is measured.
        _ = try? await client(server).stateJson("script.second")
        try await Task.sleep(for: Self.settle)
        #expect(server.received.count > 2, "received \(server.received)")
    }
}

/// A loopback HTTP server that reads each request whole, counts it, answers the first
/// `answersFirst` and drops the connection of the next one without a byte of reply. Whatever comes
/// after that (a re-send) is counted and answered 200.
final class DroppingServer: @unchecked Sendable {
    enum Drop: String, CaseIterable, Sendable {
        /// An orderly close (FIN).
        case close
        /// A reset (RST).
        case reset
    }

    let port: UInt16
    private let listener: Int32
    private let drop: Drop
    private let answersFirst: Int
    private let lock = NSLock()
    private var methods: [String] = []
    private var accepted = 0

    /// The method of each request received whole, in order.
    var received: [String] { lock.withLock { methods } }
    var connections: Int { lock.withLock { accepted } }

    init(drop: Drop, answersFirst: Int) throws {
        self.drop = drop; self.answersFirst = answersFirst
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && listen(descriptor, 16) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard ready else { close(descriptor); throw POSIXError(.EADDRINUSE) }
        listener = descriptor
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    func stop() { shutdown(listener, SHUT_RDWR); close(listener) }

    private func acceptLoop() {
        while true {
            let connection = accept(listener, nil, nil)
            guard connection >= 0 else { return }
            var on: Int32 = 1
            setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            lock.withLock { accepted += 1 }
            Thread.detachNewThread { [self] in serve(connection) }
        }
    }

    private func serve(_ connection: Int32) {
        while let method = readRequest(connection) {
            let index = lock.withLock { () -> Int in methods.append(method); return methods.count - 1 }
            if index == answersFirst {
                if drop == .reset {
                    var option = Darwin.linger(l_onoff: 1, l_linger: 0)
                    setsockopt(connection, SOL_SOCKET, SO_LINGER, &option, socklen_t(MemoryLayout<Darwin.linger>.size))
                }
                break
            }
            let reply = Array("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\n{}".utf8)
            guard write(connection, reply, reply.count) == reply.count else { break }
        }
        close(connection)
    }

    /// One whole request (its head and `Content-Length` body): its method, or nil at the end.
    private func readRequest(_ connection: Int32) -> String? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            if let head = data.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: data[..<head.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let body = lines.first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
                if data.count - head.upperBound >= body {
                    return lines.first?.split(separator: " ").first.map(String.init)
                }
            }
            let count = read(connection, &buffer, buffer.count)
            guard count > 0 else { return nil }
            data.append(contentsOf: buffer[0..<count])
        }
    }
}
#endif
