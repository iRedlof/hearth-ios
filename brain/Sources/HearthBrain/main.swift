import BrainCore
import Foundation

// The Hearth Brain add-on: reads /data, registers every secret before anything logs, wires the
// runtime through `BrainRuntime.production` (the no-redirect ChargePoint transport and the wall
// clock), publishes Supervisor discovery and serves the internal API on 0.0.0.0:8099 until the
// Supervisor's SIGTERM. Exits 0 after a requested stop, 1 when it could not start or a part failed.

let dataDirectory = URL(fileURLWithPath: "/data", isDirectory: true)
let environment = ProcessInfo.processInfo.environment
let registry = SecretRegistry()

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

await log.info("Hearth Brain \(BrainVersion.current) starting (watch-only); time zone \(options.timeZone.identifier), "
    + "retention \(options.retentionDays) days")
for warning in optionWarnings { await log.warning(warning) }
switch secret.origin {
case .created: await log.info("Created the shared secret")
case .reused: break
case .replacedDamaged: await log.warning("The shared secret file was damaged; created a new one")
}

let identity: DeviceIdentity
let store: EventStore
do {
    identity = try DeviceIdentity.loadOrCreate(path: dataDirectory.appendingPathComponent("device.json"))
    store = try await EventStore(path: dataDirectory.appendingPathComponent("brain.sqlite").path,
                                 timeZone: options.timeZone, secrets: { await registry.all() })
} catch {
    await fail("The brain could not open its files under /data: \(error)", log)
}

let runtime = BrainRuntime.production(
    store: store,
    credentials: CredentialStore(path: dataDirectory.appendingPathComponent("credentials.json"), secrets: registry),
    udid: identity.udid,
    secrets: registry,
    config: BrainRuntimeConfig(dataDirectory: dataDirectory, timeZone: options.timeZone,
                               retentionDays: options.retentionDays, logLevel: options.logLevel,
                               watchOnlySince: identity.createdAt))

let discovery = SupervisorDiscovery.fromEnvironment(environment, host: BrainHost.containerName(),
                                                    secret: secret.value, log: log)
if discovery == nil {
    await log.warning("No \(SupervisorDiscovery.tokenVariable): not running under the Supervisor, so no discovery")
}

let code = await BrainServer(runtime: runtime, store: store, secret: secret.value, log: log,
                             timeZone: options.timeZone, discovery: discovery).run()
exit(code)
