#if canImport(Darwin)
import Darwin
import Foundation
import Testing
import HearthCore

/// QA-41: does URLSession ever send a command twice by itself? Apple says it may retry a request
/// whose connection was lost when its method is idempotent (Technical Q&A QA1941): never a POST, but
/// perhaps a DELETE (the phone's own ChargePoint Leave). Counted here at a loopback server. Every
/// garage, lock, alarm, script and Hearth Brain command is a POST on `URLSession.shared` (`HaClient`).
@Suite("How often a command whose connection drops reaches the server", .serialized)
struct URLSessionResendTests {
    private static let runs = 12
    /// Long enough for a late re-send to arrive.
    private static let settle: Duration = .seconds(1)

    struct Run: Sendable { let received: Int; let connections: Int; let failed: Bool }

    /// `runs` separate servers and calls; each run's count of whole `method` requests it received.
    private func measure(_ method: String, _ drop: DroppingServer.Drop, over transport: String = "shared",
                         call: @escaping @Sendable (URL) async throws -> Void) async throws -> [Run] {
        let all = try await withThrowingTaskGroup(of: Run.self) { group in
            for index in 0..<Self.runs {
                group.addTask {
                    let server = try DroppingServer(drop: drop, resets: index.isMultiple(of: 2))
                    defer { server.stop() }
                    let base = try #require(URL(string: "http://127.0.0.1:\(server.port)"))
                    if drop != .newConnection {
                        // Answered, on a connection then kept alive: the read before every command.
                        _ = try await URLSession.shared.data(from: base.appendingPathComponent("preflight"))
                        // Sent at once, and up to 11 ms later, across the moment the server closes.
                        try await Task.sleep(for: .milliseconds(index))
                    }
                    var failed = false
                    do { try await call(base) } catch { failed = true }
                    try await Task.sleep(for: Self.settle)
                    return Run(received: server.received.filter { $0.hasSuffix(" /command") }.count,
                               connections: server.connections, failed: failed)
                }
            }
            return try await group.reduce(into: [Run]()) { $0.append($1) }
        }
        print("RESEND | \(ProcessInfo.processInfo.operatingSystemVersionString) | \(transport) | \(method) | \(drop) | "
            + "received \(all.map(\.received)) | connections \(all.map(\.connections)) | failed \(all.filter(\.failed).count)/\(all.count)")
        return all
    }

    private static func send(_ method: String, _ base: URL) async throws {
        var request = URLRequest(url: base.appendingPathComponent("command"))
        request.httpMethod = method
        if method == "POST" { request.httpBody = Data("{}".utf8) }
        _ = try await URLSession.shared.data(for: request)
    }

    @Test("A POST reaches the server at most once", arguments: DroppingServer.Drop.allCases)
    func post(_ drop: DroppingServer.Drop) async throws {
        let runs = try await measure("POST", drop) { try await Self.send("POST", $0) }
        #expect(runs.allSatisfy { $0.received <= 1 })
        if drop != .closedIdle { #expect(runs.allSatisfy { $0.received == 1 && $0.failed }) }
    }

    /// The Arm key's action ends at that moment (QA-462). The server reads the whole request and never answers it.
    @Test("The system says when an alarm command has gone out, before any answer, and it still arrives once")
    func bodySentIsTold() async throws {
        for resets in [false, true] {
            let server = try DroppingServer(drop: .newConnection, resets: resets)
            defer { server.stop() }
            let config = HaConfig(baseUrl: "http://127.0.0.1:\(server.port)", token: "inert", entityId: "")
            let (moments, tell) = AsyncStream<Void>.makeStream()
            await #expect(throws: (any Error).self) {
                try await HaClient(config).callService(domain: "alarm_control_panel", service: "command", entityId: "alarm_control_panel.home",
                                                       bodySent: { tell.yield() })
            }
            tell.finish()
            #expect(await moments.reduce(0) { count, _ in count + 1 } >= 1, "never told")
            try await Task.sleep(for: Self.settle)
            #expect(server.received == ["POST /api/services/alarm_control_panel/command"])
        }
    }

    @Test("DELETE and GET, which URLSession may retry", arguments: ["DELETE", "GET"], DroppingServer.Drop.allCases)
    func idempotent(_ method: String, _ drop: DroppingServer.Drop) async throws {
        _ = try await measure(method, drop) { try await Self.send(method, $0) }
    }

    /// `CpURLSessionTransport` gives every call its own session, so it never reuses a connection.
    @Test("The phone's own ChargePoint transport", arguments: ["POST", "DELETE"])
    func chargePointTransport(_ method: String) async throws {
        _ = try await measure(method, .newConnection, over: "ChargePoint") { base in
            var request = URLRequest(url: base.appendingPathComponent("command"))
            request.httpMethod = method
            if method == "POST" { request.httpBody = Data("{}".utf8) }
            let prepared = try CpURLSessionTransport().prepare(request)
            prepared.start()
            _ = try await prepared.response()
        }
    }
}

/// A loopback HTTP server that reads each request whole and counts it, then drops the first
/// one whose path ends in `/command` as `drop` says. Whatever comes after that (a re-send) is counted and answered 200.
final class DroppingServer: @unchecked Sendable {
    enum Drop: String, CaseIterable, Sendable {
        /// The command opens the connection; the server reads it and drops the connection.
        case newConnection
        /// The command goes out on a kept-alive connection; the server reads it and drops it.
        case reusedAfterRequest
        /// The server closes the kept-alive connection just before the command comes on it.
        case closedIdle
    }

    let port: UInt16
    private let listener: Int32
    private let drop: Drop
    /// Drop with a reset (RST) rather than an orderly close (FIN).
    private let resets: Bool
    private var dropped = false
    private let lock = NSLock()
    private var methods: [String] = []
    private var accepted = 0

    /// Each request received whole, in order.
    var received: [String] { lock.withLock { methods } }
    var connections: Int { lock.withLock { accepted } }

    init(drop: Drop, resets: Bool) throws {
        self.drop = drop; self.resets = resets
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
        while let line = readRequest(connection) {
            let drops = lock.withLock { () -> Bool in
                methods.append(line)
                guard line.hasSuffix("/command"), drop != .closedIdle, !dropped else { return false }
                dropped = true
                return true
            }
            if drops {
                if resets {
                    var option = Darwin.linger(l_onoff: 1, l_linger: 0)
                    setsockopt(connection, SOL_SOCKET, SO_LINGER, &option, socklen_t(MemoryLayout<Darwin.linger>.size))
                }
                break
            }
            let reply = Array("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\n{}".utf8)
            guard write(connection, reply, reply.count) == reply.count else { break }
            if drop == .closedIdle, line.hasSuffix("/preflight") {
                usleep(3000)   // among the clients' 0–11 ms, so some sends meet the close
                break
            }
        }
        close(connection)
    }

    /// One whole request (its head and `Content-Length` body) as "METHOD /path", or nil at the end.
    private func readRequest(_ connection: Int32) -> String? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            if let head = data.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: data[..<head.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let body = lines.first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
                if data.count - head.upperBound >= body {
                    return lines.first.map { $0.split(separator: " ").prefix(2).joined(separator: " ") }
                }
            }
            let count = read(connection, &buffer, buffer.count)
            guard count > 0 else { return nil }
            data.append(contentsOf: buffer[0..<count])
        }
    }
}
#endif
