import Foundation

/// What the add-on does to /data before any account runs, in this order (Task 1 and 2 reviews):
/// 1. sweep the temporaries `OwnerOnlyFile.write` left, at the root and in every `accounts/<id>/`
///    (a session temporary holds cookies);
/// 2. `Migration03.run`: the 0.2 files are archived, their secrets deleted, and accounts.json is
///    written last (production and sandbox alike);
/// 3. `AccountStore.load`, which refuses to load until the migration has written accounts.json;
/// 4. the process's one `MasterKey` (every account's sealed credentials share it).
/// Only then may the gate open its `GateBook` (gate.json is never written before accounts.json).
public enum BrainBoot {
    public struct Prepared: Sendable {
        public let swept: Int
        public let migration: Migration03.Outcome
        public let accounts: AccountStore
        public let records: Int
        public let master: MasterKey
    }

    public static func prepare(dataDirectory: URL, role: BrainRole, clock: any BrainClock) async throws -> Prepared {
        let swept = try BrainDataDirectory.sweepTemporaries(in: dataDirectory)
            + BrainDataDirectory.sweepAccountTemporaries(in: dataDirectory)
        let migration = try Migration03.run(dataDirectory: dataDirectory, role: role)
        let accounts = AccountStore(dataDirectory: dataDirectory, role: role, clock: clock)
        let records = try await accounts.load().count
        let master = try MasterKey.loadOrCreate(at: dataDirectory.appendingPathComponent(MasterKey.fileName))
        return Prepared(swept: swept, migration: migration, accounts: accounts, records: records, master: master)
    }
}
