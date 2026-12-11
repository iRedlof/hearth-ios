import BrainCore
import Foundation

// The Hearth Brain add-on: reads /data, registers every secret before anything logs, takes its
// role from `HEARTH_BRAIN_ROLE` (missing or unknown: the sandbox), loads every account through
// `AccountHost` (each on the no-redirect ChargePoint transport over one shared HTTP client, behind
// the shared gate, with the wall clock), publishes Supervisor discovery and serves the internal API
// on 0.0.0.0:8099 until the Supervisor's SIGTERM. Exits 0 after a requested stop, 1 when it could
// not start or a part failed.

let dataDirectory = URL(fileURLWithPath: "/data", isDirectory: true)
let environment = ProcessInfo.processInfo.environment
let registry = SecretRegistry()

// Before anything else touches /data: a crash between a write and its rename leaves a temporary
// file behind, and a credentials one holds the password. Logged once the log exists.
// Each account's own directory too (the sweep does not recurse; a session temporary holds cookies).
let sweep = Result {
    try BrainDataDirectory.sweepTemporaries(in: dataDirectory) + BrainDataDirectory.sweepAccountTemporaries(in: dataDirectory)
}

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

// The role is the add-on's, never an option: anything but exactly "production" is the sandbox.
let role = BrainRole.from(environment: environment)
await log.info("Role: \(role.rawValue) (at most \(role.maxAccounts) account(s))")

// The process's one HTTP client (ChargePoint and Supervisor discovery), made once nothing above
// can fail. BrainServer shuts it down after every part of the brain has stopped.
let http = CpHTTPClient()
// Boot order (Task 1 and 2 reviews): the sweep above, then the 0.3 migration (Task 1's
// `Migration03.run`, which writes accounts.json last), then the accounts load, and only then the
// gate (Task 2's `GateBook` never writes gate.json before accounts.json exists). One
// `MasterKey.loadOrCreate` per process is shared by every account's sealed credentials.
// INTERIM until Tasks 1 and 2 merge: `AccountStore` and `ChargePointGate` take these two places.
let accounts = InterimAccountRegistry(dataDirectory: dataDirectory, role: role, clock: WallClock())
do {
    _ = try await accounts.load()
} catch {
    await fail("accounts.json could not be read: \(error)", log)
}
let gate = InterimGate(clock: WallClock())
let config = BrainRuntimeConfig(timeZone: options.timeZone, retentionDays: options.retentionDays,
                                logLevel: options.logLevel, runCadence: options.runCadence)
let host = AccountHost(role: role, registry: accounts, gate: gate, secrets: registry, log: log,
                       clock: WallClock(), keyDirectory: dataDirectory, phoneIds: PhoneIds(key: Data(secret.value.utf8)),
                       factory: AccountHost.productionFactory(role: role, gate: gate, http: http, secrets: registry,
                                                              keyDirectory: dataDirectory, config: config))

// A damaged device.json or brain.sqlite of an account is never replaced on its own (a new udid
// is a new device to ChargePoint; the history is the owner's): the brain refuses to start, and
// the one line names the file and the fix (DOCS.md "Recovery").
do {
    try await host.start()
} catch {
    await fail("An account could not be opened: \(error)", log)
}

let discovery = SupervisorDiscovery.fromEnvironment(environment, host: BrainHost.containerName(),
                                                    secret: secret.value, http: http, log: log)
if discovery == nil {
    await log.warning("No \(SupervisorDiscovery.tokenVariable): not running under the Supervisor, so no discovery")
}

let code = await BrainServer(host: host, secret: secret.value, log: log, timeZone: options.timeZone,
                             discovery: discovery, http: http).run()
exit(code)
