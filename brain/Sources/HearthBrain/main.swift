import BrainCore
import Foundation

// The Hearth Brain add-on: reads /data, registers every secret before anything logs, wires the
// runtime through `BrainRuntime.production` (the no-redirect ChargePoint transport over one shared
// HTTP client, and the wall clock), publishes Supervisor discovery and serves the internal API on
// 0.0.0.0:8099 until the Supervisor's SIGTERM. Exits 0 after a requested stop, 1 when it could
// not start or a part failed.

let dataDirectory = URL(fileURLWithPath: "/data", isDirectory: true)
let environment = ProcessInfo.processInfo.environment
let registry = SecretRegistry()

// Before anything else touches /data: a crash between a write and its rename leaves a temporary
// file behind, and a credentials one holds the password. Logged once the log exists.
let sweep = Result { try BrainDataDirectory.sweepTemporaries(in: dataDirectory) }

/// Logs `error` (redacted) and exits 1: the Supervisor shows the add-on as stopped, and its
/// watchdog restarts it.
func fail(_ message: String, _ log: BrainLog) async -> Never {
    await log.error(message)
    exit(1)
}

// The Supervisor token first: it is in the environment before anything else is read.
if let token = environment[SupervisorDiscovery.tokenVariable], !token.isEmpty {
    await registry.add(credentials: [token])
}
let (options, optionWarnings) = BrainOptions.load(from: dataDirectory.appendingPathComponent("options.json"),
                                                  environment: environment)
let log = BrainLog(secrets: registry, clock: WallClock(), minimumLevel: options.logLevel)

let secret: BrainSecret
do {
    secret = try BrainSecret.loadOrCreate(at: dataDirectory.appendingPathComponent("secret"))
} catch {
    await fail("The shared secret could not be read or created: \(error)", log)
}
await registry.add(credentials: [secret.value])

await log.info("Hearth Brain \(BrainVersion.current) starting; time zone \(options.timeZone.identifier), "
    + "retention \(options.retentionDays) days")
for warning in optionWarnings { await log.warning(warning) }
switch sweep {
case .success(let removed): await log.info("Removed \(removed) left-over temporary file(s) from /data")
case .failure(let error): await log.error("Could not remove left-over temporary files from /data: \(error)")
}
switch secret.origin {
case .created: await log.info("Created the shared secret")
case .reused: break
case .replacedDamaged: await log.warning("The shared secret file was damaged; created a new one")
}

// A damaged device.json or brain.sqlite is never replaced on its own (a new udid is a new
// device to ChargePoint; the history is the owner's): the brain refuses to start, and the one
// line names the file and the fix (DOCS.md "Recovery").
let identity: DeviceIdentity
do {
    identity = try DeviceIdentity.loadOrCreate(path: dataDirectory.appendingPathComponent("device.json"))
} catch {
    await fail(BrainDataDirectory.cannotOpenLine(file: "device.json", error: error), log)
}
let store: EventStore
do {
    store = try await EventStore(path: dataDirectory.appendingPathComponent("brain.sqlite").path,
                                 timeZone: options.timeZone, secrets: { await registry.all() })
} catch {
    await fail(BrainDataDirectory.cannotOpenLine(file: "brain.sqlite", error: error), log)
}

// The process's one HTTP client (ChargePoint and Supervisor discovery), made once nothing above
// can fail. BrainServer shuts it down after every part of the brain has stopped.
let http = CpHTTPClient()
let runtime = BrainRuntime.production(
    store: store,
    credentials: CredentialStore(path: dataDirectory.appendingPathComponent("credentials.json"), secrets: registry),
    udid: identity.udid,
    secrets: registry,
    http: http,
    config: BrainRuntimeConfig(dataDirectory: dataDirectory, timeZone: options.timeZone,
                               retentionDays: options.retentionDays, logLevel: options.logLevel,
                               watchOnlySince: identity.createdAt, runCadence: options.runCadence))

// The push files are read (and their tokens and key registered as secrets) before the loop starts.
let push = await runtime.pushes.status
await log.info("Pushes: " + (push.configured ? "APNs key set" : "no APNs key yet (DOCS.md: Pushes to your iPhone)")
    + ", \(push.devices) phone(s) registered")

let discovery = SupervisorDiscovery.fromEnvironment(environment, host: BrainHost.containerName(),
                                                    secret: secret.value, http: http, log: log)
if discovery == nil {
    await log.warning("No \(SupervisorDiscovery.tokenVariable): not running under the Supervisor, so no discovery")
}

let code = await BrainServer(runtime: runtime, store: store, secret: secret.value, log: log,
                             timeZone: options.timeZone, discovery: discovery, http: http).run()
exit(code)
