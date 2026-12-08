import Foundation
import Hummingbird
import Logging
import ServiceLifecycle
import UnixSignals
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Where the API listens. The add-on binds every interface of its own container on 8099; the
/// container is reachable only on HA's private add-on network (config.yaml exposes no host port).
public struct BrainServerSettings: Sendable {
    public static let addOnHost = "0.0.0.0"
    public static let addOnPort = 8099

    public let host: String
    /// 0 lets the system pick a free port (tests).
    public let port: Int
    /// How long a SIGTERM waits for in-flight work before cancelling it, and how long the
    /// cancelled work then gets before the group gives up on it. Together under the 10 s the
    /// Supervisor waits after its SIGTERM before it kills the add-on.
    public let shutdownGrace: Duration
    public let cancellationGrace: Duration
    /// A connection with no request for this long is closed.
    public let idleTimeout: Duration

    public init(host: String = BrainServerSettings.addOnHost, port: Int = BrainServerSettings.addOnPort,
                shutdownGrace: Duration = .seconds(8), cancellationGrace: Duration = .seconds(1),
                idleTimeout: Duration = .seconds(30)) {
        self.host = host
        self.port = port
        self.shutdownGrace = shutdownGrace
        self.cancellationGrace = cancellationGrace
        self.idleTimeout = idleTimeout
    }
}

/// What stops the brain. `wait()` returns when a stop is requested, or when its task is cancelled.
public protocol ShutdownSignal: Sendable {
    func wait() async
}

/// SIGTERM (the Supervisor stopping the add-on) or SIGINT.
public struct UnixShutdownSignal: ShutdownSignal {
    public init() {}

    public func wait() async {
        for await _ in await UnixSignalsSequence(trapping: .sigterm, .sigint) { return }
    }
}

/// The whole brain as one ServiceLifecycle group (the ChargePoint HTTP client, the runtime's loop,
/// the command queue, the HTTP server and Supervisor discovery), with the log relay running beside it.
///
/// On the shutdown signal the group stops gracefully in reverse order: discovery stops retrying,
/// the server stops accepting and finishes its in-flight requests, the command being run is
/// cancelled, then the runtime's loop (`run()` returns promptly on cancellation), and last the
/// ChargePoint HTTP client is shut down, once nothing can call ChargePoint any more. Work still
/// running after `shutdownGrace` is cancelled, with `cancellationGrace` to end. The relay is then
/// finished and drains its lines. Every task is a child of the group, so none is left running; the WAL
/// is checkpointed and `run()` returns 0 (carry-forward item 4). It returns 1 when a service
/// failed or the group ended without being asked to.
public struct BrainServer: Sendable {
    let runtime: BrainRuntime
    let store: EventStore
    let api: BrainAPI
    let commands: CommandQueue
    let log: BrainLog
    let settings: BrainServerSettings
    let discovery: SupervisorDiscovery?
    let signal: any ShutdownSignal
    let onListening: @Sendable (Int) async -> Void
    let http: CpHTTPClient?

    /// `log` must use the runtime's `SecretRegistry`, with the shared secret already registered.
    /// `http`, when given, is the client the runtime's transport uses: the group owns its shutdown.
    public init(runtime: BrainRuntime, store: EventStore, secret: String, log: BrainLog, timeZone: TimeZone,
                settings: BrainServerSettings = BrainServerSettings(), discovery: SupervisorDiscovery?,
                http: CpHTTPClient? = nil, signal: any ShutdownSignal = UnixShutdownSignal(),
                onListening: @escaping @Sendable (Int) async -> Void = { _ in }) {
        let commands = CommandQueue()
        self.runtime = runtime
        self.store = store
        self.commands = commands
        api = BrainAPI(runtime: runtime, store: store, secret: secret, commands: commands, log: log, timeZone: timeZone)
        self.log = log
        self.settings = settings
        self.discovery = discovery
        self.signal = signal
        self.onListening = onListening
        self.http = http
    }

    public func run() async -> Int32 {
        let relay = LogRelay()
        let logger = relay.logger(label: "server", level: log.minimumLevel)
        // The relay runs beside the service group, never inside it, so the group's cancellation
        // cannot cut it short: it is finished once the group is done and drains every line.
        return await withTaskGroup(of: Void.self) { outer in
            outer.addTask { [log] in await relay.run(into: log) }
            let code = await runGroup(ServiceGroup(configuration: groupConfiguration(logger: logger)))
            relay.finish()
            await outer.waitForAll()
            await checkpoint()
            await log.info("Hearth Brain stopped")
            return code
        }
    }

    /// Runs the group until the signal's graceful shutdown (0) or a failure (1).
    private func runGroup(_ group: ServiceGroup) async -> Int32 {
        let requested = StopRequest()
        return await withTaskGroup(of: Void.self) { tasks in
            tasks.addTask { [signal, log] in
                await signal.wait()
                guard !Task.isCancelled else { return }
                await requested.mark()
                await log.info("Stop requested; shutting down")
                await group.triggerGracefulShutdown()
            }
            var code: Int32 = 0
            do {
                try await group.run()
                if await !requested.isMarked {
                    await log.error("A part of the brain stopped on its own; exiting so the Supervisor restarts it")
                    code = 1
                }
            } catch {
                await log.error("The brain stopped after a failure: \(error)")
                code = 1
            }
            tasks.cancelAll()
            return code
        }
    }

    private func groupConfiguration(logger: Logger) -> ServiceGroupConfiguration {
        var services: [ServiceGroupConfiguration.ServiceConfiguration] = []
        // First in the list, so the reverse-order stop reaches it last.
        if let http { services.append(.init(service: HTTPClientService(http: http, log: log))) }
        services += [
            .init(service: TaskService { [runtime] in await runtime.run() }),
            .init(service: TaskService { [commands, runtime] in await commands.run(on: runtime) }),
            .init(service: application(logger: logger)),
        ]
        if let discovery {
            services.append(.init(service: TaskService { _ = await discovery.publish() },
                                  successTerminationBehavior: .ignore))
        }
        var configuration = ServiceGroupConfiguration(services: services, logger: logger)
        configuration.maximumGracefulShutdownDuration = settings.shutdownGrace
        // When cancelled work is still running after `cancellationGrace`, ServiceLifecycle ends the
        // process with a `fatalError` ("Cancellation took longer than allowed"), about 9 s after the
        // SIGTERM. Accepted: the Supervisor would SIGKILL at 10 s anyway, and every /data write is
        // atomic (rename) and the store is WAL, so a crash there leaves every file consistent.
        configuration.maximumCancellationDuration = settings.cancellationGrace
        return configuration
    }

    private func application(logger: Logger) -> some Service {
        let log = log
        let onListening = onListening
        let host = settings.host
        let idleMilliseconds = Int64(settings.idleTimeout.components.seconds * 1000
            + settings.idleTimeout.components.attoseconds / 1_000_000_000_000_000)
        return Application(
            responder: api.responder(),
            server: .http1(configuration: .init(idleTimeout: .milliseconds(idleMilliseconds))),
            configuration: ApplicationConfiguration(address: .hostname(host, port: settings.port), serverName: nil),
            onServerRunning: { channel in
                let port = channel.localAddress?.port ?? 0
                await log.info("API listening on \(host):\(port)")
                await onListening(port)
            },
            logger: logger)
    }

    private func checkpoint() async {
        do {
            try await store.checkpoint()
        } catch {
            await log.error("The event store could not be checkpointed at shutdown: \(error)")
        }
    }
}

/// The container's hostname: the name the `hearth_brain` integration reaches the add-on by on
/// HA's add-on network (`<repository hash>-hearth-brain`).
public enum BrainHost {
    public static func containerName() -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count - 1) == 0 else { return "localhost" }
        let name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return name.isEmpty ? "localhost" : name
    }
}

/// Whether the stop was asked for (by the signal) rather than a service ending on its own.
private actor StopRequest {
    private(set) var isMarked = false
    func mark() { isMarked = true }
}

/// Holds the ChargePoint HTTP client open until the group stops, then shuts it down. It is
/// shut down on a cancelled group too (a failed part), so no connection outlives `run()`.
private struct HTTPClientService: Service {
    let http: CpHTTPClient
    let log: BrainLog

    func run() async throws {
        do {
            try await gracefulShutdown()
        } catch {
            // Cancelled: the group is ending without a graceful stop. Shut down all the same.
        }
        do {
            try await http.shutdown()
        } catch {
            await log.error("The ChargePoint HTTP client did not shut down cleanly: \(error)")
        }
    }
}

/// A long-running body as a service, cancelled when the group shuts down gracefully.
private struct TaskService: Service {
    let body: @Sendable () async -> Void

    func run() async throws {
        await cancelWhenGracefulShutdown { await body() }
    }
}
