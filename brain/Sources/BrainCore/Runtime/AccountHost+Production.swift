import Foundation
import HearthCore

extension AccountHost {
    /// How the add-on builds each account's runtime (tests pass their own factory):
    /// - its directory (`accounts/<id>/`, 0700) holds its device.json (its own ChargePoint udid),
    ///   brain.sqlite, its sealed credentials and every state file;
    /// - every ChargePoint call goes through `cpNoRedirectTransport` over the process's one `http`
    ///   client (carry-forward item 1), wrapped by the shared `gate` and then the account's pause,
    ///   so a paused account's call never even waits for the gate;
    /// - its periodic reads start at its slot (`gate.staggerOffset`).
    /// A damaged device.json or brain.sqlite is never replaced on its own (a new udid is a new
    /// device to ChargePoint; the history is the owner's): the build throws, naming the file.
    /// `master` is the process's one `MasterKey`: every account's sealed credentials share it.
    public static func productionFactory(role: BrainRole, gate: any CallGate, http: CpHTTPClient,
                                         secrets: SecretRegistry, keyDirectory: URL, master: MasterKey,
                                         config: BrainRuntimeConfig) -> AccountUnitFactory {
        // One book for every account: station details are public data (0.3.9).
        let stationInfo = StationInfoBook(url: keyDirectory.appendingPathComponent("station-info.json"))
        let runs = ActiveRuns()
        return { record, directory, pause in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let identity = try DeviceIdentity.loadOrCreate(path: directory.appendingPathComponent("device.json"))
            let store = try await EventStore(path: directory.appendingPathComponent("brain.sqlite").path,
                                             timeZone: config.timeZone, secrets: { await secrets.all() })
            // Sealed under the account's own data key (wrapped by `master`), AAD bound to its id.
            let credentials = SealedCredentialStore(directory: directory, account: record.id, master: master,
                                                    secrets: secrets)
            let transport = pause.guarding(gate.transport(cpNoRedirectTransport(http), account: record.id))
            let context = AccountContext(
                id: record.id, role: role, directory: directory, keyDirectory: keyDirectory, store: store,
                credentials: credentials, transport: transport, clock: WallClock(), udid: identity.udid,
                secrets: secrets, admission: gate, pause: pause,
                readStagger: await gate.staggerOffset(account: record.id, period: ReadPolicy.mapEvery),
                phoneSeenAt: record.lastSeenAt ?? record.createdAt, stationInfo: stationInfo, runs: runs)
            var accountConfig = config
            accountConfig.watchOnlySince = identity.createdAt
            return AccountUnit(id: record.id, runtime: AccountRuntime(context: context, config: accountConfig),
                               commands: CommandQueue(), pause: pause)
        }
    }
}
