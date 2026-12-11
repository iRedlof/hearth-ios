# Hearth Brain — Multi-account + Sandbox Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:**
- One brain process serves several isolated ChargePoint accounts behind one shared ChargePoint gate.
- A second add-on instance (the sandbox) holds only the test account. Every release passes the live E2E there before
  production gets it.
- The owner's iPhone controls its account fully through Home Assistant.

**Spec:** `docs/superpowers/specs/2026-12-08-brain-multi-account-design.md` (sections cited as §n).

**Architecture:**
- `BrainRuntime` becomes `AccountRuntime`, one per account, owned by `AccountHost`.
- Every ChargePoint transport is wrapped by the shared `ChargePointGate`.
- The role (production or sandbox) is fixed by the add-on's `HEARTH_BRAIN_ROLE`.
- The integration holds one slug-pinned config entry per instance and routes `/api/hearth_brain/{instance}/…`.

**Tech stack:** as Phase 2/3 (Swift 6.4, Hummingbird 2, SQLite.swift and swift-crypto, all already dependencies;
HA 2026.10; React 19; iOS 17).

## Global Constraints

- **Isolation is the review bar.** No code path may take an account id or installId from one account and touch
  another account's files, session, queue or log.
  - Every new route has an isolation test.
- **Today's per-account rules are unchanged** inside `AccountRuntime`: SignInMachine, watch-only (default ON, fails
  safe), the 5/h cap, BlockHold, the preflight, permits, the durable receive and the no-redirect transport.
- **No email, password, cookie, token, installId or haUserId** in logs, events or admin replies.
  - The installId is registered as a redaction secret because it selects an account.
- **Sandbox fails safe.** An unknown role means sandbox. Sandbox limits are constants, not options.
- **Versions:**
  - brain and sandbox add-on `0.3.0`, with `BrainVersion.current` in step;
  - integration `0.3.0`;
  - production `ha/hearth_brain/config.yaml` stays `0.2.15` until Task 9's promote commit.
- No Co-Authored-By, conventional commits, and every PR waits for the Codex review. An opus implementer and an opus
  reviewer per task.
- **All automated, Simulator and agent testing targets the sandbox.** Nothing in this plan signs in to the owner's
  MAIN account except the owner, on the phone, in Task 9 step 6.

## Rulings made while writing the plan

- **M1: phone → account.**
  - **The rule:** the app's existing `CpPushIdentity.installId`, sent as `X-Hearth-Install`, is bound to one account.
    An allowlisted HA user's app may self-link (create, or pick an unbound account). Re-linking a bound account needs
    an admin Unlink first (§6).
  - **Why:** every allowlisted user is the owner today, so a dashboard pairing step adds no security.
  - **Cost if wrong:** add a dashboard confirm to `POST /v1/phone/link`.
- **M2: no account in both instances.**
  - **The rule:** enforced in the integration with an email HMAC fingerprint per entry (§3). The integration is the
    only place that sees both instances.
  - **Cost if wrong:** move the check to the brains with a shared salt.
- **M3: cross-instance IP hold.**
  - **The rule:** the integration's coordinator relays `ipHold` between the instances every poll (15 s). There is no
    shared `/share` file, so the add-ons need no extra mapping.
  - **Cost if wrong:** up to 15 s of overlap after a block.
- **M4: a DataDome block on any account also holds every other account's background sign-ins**, beyond the owner's
  "background reads" rule.
  - **Why:** DataDome judges the IP.
  - **Cost if wrong:** a slower automatic recovery for the other accounts. The owner's "Sign in now" still gets one
    try.
- **M5: production migration creates no account.** The legacy credentials and session are deleted, and the rest is
  archived in `legacy-0.2/` (§8.5). This follows owner decision 5.
- **M6: the promotion gate is a checked-in pass record** (`ha/releases/<v>.json`), checked by CI against the
  published digest.
- **M7: `watchOnlyOff` from a phone route needs `"confirmed": true`.** It guards against a stray call, and the
  dashboard's existing route is unchanged.

## Review Focus (whole plan)

1. **Install A calls `/v1/phone/command` while bound to account A.** Nothing reaches B's queue, log or session.
   Test: Task 3, `phoneRoutesNeverCrossAccounts`.
2. **The sandbox add-on is started with no role env.** It runs as sandbox: 1 account max, no idle reads. Tests:
   Task 0, `missingRoleIsSandbox`; Task 3, `sandboxNoIdleReads`.
3. **DataDome blocks account A's map read.**
   - B's idle reads and background sign-ins stop.
   - B's lane-1 accept still gets one try.
   - The sandbox stops all calls within one poll.
   - Tests: Task 2, `breakerHoldsBackgroundForAll`; Task 4, `holdRelaysToOtherInstance`.
4. **Production migration from a 0.2.15 fixture.** No `credentials.json` or `session.json` remains anywhere, the IP
   history survives, and a crash mid-move reruns cleanly. Test: Task 1, `migrationFrom0215`.
5. **CI with a production version lacking a pass record fails.** Test: Task 5, `promotionGateRefusesUntested`.
6. **The test account's email is saved on production while the sandbox holds it.** The answer is 409
   `account-in-other-instance`, and nothing is forwarded. Test: Task 4, `fingerprintRefusesCrossInstance`.

---

## Lanes

| Lane | Task | Owns (disjoint) | Can start |
|---|---|---|---|
| — | 0 Contracts | `brain/Sources/BrainCore/Accounts/AccountTypes.swift`, `brain/Sources/BrainCore/Gate/GateTypes.swift`, `brain/Tests/Fixtures/wire-0.3/*.json` | first, ~1 h |
| A | 1 Account store + migration | `brain/Sources/BrainCore/Accounts/*` (not AccountTypes) | after 0 |
| B | 2 Shared gate | `brain/Sources/BrainCore/Gate/*` (not GateTypes) | after 0 |
| C | 3 Engine | `brain/Sources/BrainCore/{Runtime,API,Server,Push,SignIn}/*`, `brain/Sources/HearthBrain/main.swift` | after 0 (stubs for A/B) |
| D | 4 HA integration | `ha/custom_components/hearth_brain/*`, `ha/tests/*` | after 0 (fixtures) |
| E | 5 Sandbox packaging + promotion gate | `ha/hearth_brain_sandbox/*`, `ha/hearth_brain/config.yaml`, `ha/deploy.sh`, `.github/workflows/brain.yml`, `ha/releases/*`, `scripts/brain-promote.sh` | at once |
| F | 6 Dashboard | rlchandani/ha-dashboard `src/pages/brain/*`, `src/app/brainRoute.tsx`, the app router | after 0 (fixtures) |
| G | 7 iPhone | `HearthCore/Sources/HearthCore/HaBrain*.swift`, `HearthKit/Sources/HearthKit/CpBrain*.swift`, `Hearth/Settings/*`, `Shared/CpBrain*.swift`, `project.yml` | after 0 (fixtures) |
| H | 8 Test/QA retarget | `scripts/brain-e2e.sh`, `scripts/brain-e2e/*`, `docs/BRAIN-TESTING.md`, `AGENTS.md` (testing section) | at once |
| — | 9 Release and migration | none (ops) | after all |

The wire fixtures from Task 0 are the contract for D, F and G. If one changes, Task 0's owner updates the fixture,
and every lane's fixture test fails until it adapts.

---

### Task 0: Contracts (types and wire fixtures)

**Files:**
- Create: `brain/Sources/BrainCore/Accounts/AccountTypes.swift`, `brain/Sources/BrainCore/Gate/GateTypes.swift`
- Create: fixtures `brain/Tests/Fixtures/wire-0.3/`:
  - `brain.json`, `accounts.json`;
  - `phone-link-unbound.json`, `phone-link-bound.json`;
  - `error-not-bound.json`, `error-brain-too-old.json`, `error-account-bound.json`,
    `error-account-in-other-instance.json`, `error-accounts-full.json`.
- Test: `brain/Tests/BrainCoreTests/WireContractTests.swift`

**Produces (Swift):**
```swift
public enum BrainRole: String, Sendable { case production, sandbox
  public static func from(environment: [String: String]) -> BrainRole   // missing/unknown → .sandbox
  public var maxAccounts: Int                                           // 5 | 1
  public var forcesTest: Bool }                                         // false | true
public struct AccountId: RawRepresentable, Hashable, Codable, Sendable { public let rawValue: String
  public init?(rawValue: String)        // ^acc_[0-9A-HJKMNP-TV-Z]{8}$
  public static func random() -> AccountId }
public enum AccountState: String, Codable, Sendable { case active, paused }
public struct InstallBinding: Codable, Sendable, Equatable {
  public let installId: UUID; public let deviceModel: String?; public let appVersion: String?
  public let haUserId: String?; public let boundAt: Date }
public struct AccountRecord: Codable, Sendable, Equatable {
  public let id: AccountId; public var nickname: String; public let test: Bool; public var state: AccountState
  public var bindings: [InstallBinding]; public let createdAt: Date; public var lastSeenAt: Date? }
public enum GateLane: Int, Comparable, Sendable { case offerWindow = 1, joinLeave = 2, runRead = 3, background = 4
  @TaskLocal public static var current: GateLane = .background }
public struct IpHold: Codable, Sendable, Equatable { public let until: Date; public let cause: String  // "dataDome"
  public let source: BrainRole }
```
**Produces (wire):** each fixture is the exact JSON of §6.
- `AccountSummary` = `{id, nickname, test, state, phones:[{deviceModel, appVersion, boundAt}],
  status:{health, inLine, charging, autoOn, watchOnly}, counts:{today:{requests, failed, dropped, signIns}, week:{…}},
  lastSeenAt}`.

- [ ] Write `WireContractTests`: each fixture decodes into the DTOs, and encoding gives the fixture byte for byte
  (sorted keys). `missingRoleIsSandbox`: `BrainRole.from([:]) == .sandbox`. `AccountId` rejects lowercase, `I`, `L`, `O` and `U`.
- [ ] Run them, see them fail, implement, see them pass. Commit
  `feat(brain): multi-account contracts and wire fixtures`.

**Review Focus:** no field in any fixture can carry an email or a token. The role fails safe.

### Task 1 (Lane A): Account store, sealed credentials, migration

**Files:**
- Create in `brain/Sources/BrainCore/Accounts/`: `AccountStore.swift`, `MasterKey.swift`,
  `SealedCredentialStore.swift`, `CredentialVault.swift`, `Migration03.swift`.
- Test in `brain/Tests/BrainCoreTests/`: `AccountStoreTests.swift`, `SealedCredentialStoreTests.swift`,
  `Migration03Tests.swift`, and a fixture directory `Fixtures/data-0.2.15/`.

**Produces:**
```swift
public protocol CredentialVault: Actor {            // today's CredentialStore surface, so C swaps types only
  var revision: String { get }
  func load() async throws -> CpCredentials?
  func loadRevisioned() async throws -> (credentials: CpCredentials?, revision: String)
  func save(_ c: CpCredentials) async throws -> Bool
  func forget() throws
  func invalidateCache() }
extension CredentialStore: CredentialVault {}       // the existing type conforms unchanged
public struct MasterKey: Sendable { public static func loadOrCreate(at: URL) throws -> MasterKey }
public actor SealedCredentialStore: CredentialVault {
  public init(directory: URL, account: AccountId, master: MasterKey, secrets: SecretRegistry) }
public enum AccountStoreError: Error, Equatable { case full, unknown(AccountId), alreadyBound(AccountId),
  installBound(AccountId), duplicateEmail, badNickname }
public actor AccountStore {
  public init(dataDirectory: URL, role: BrainRole, clock: any BrainClock)
  public func load() throws -> [AccountRecord]
  public func create(nickname: String) throws -> AccountRecord          // test = role.forcesTest; .full past max
  public func account(forInstall: UUID) -> AccountId?
  public func bind(_ install: UUID, to: AccountId, model: String?, appVersion: String?, haUserId: String?) throws
  public func unbind(install: UUID) throws
  public func update(_ id: AccountId, nickname: String?, state: AccountState?) throws
  public func touch(_ id: AccountId, at: Date)                          // flushed at most once a minute
  public func remove(_ id: AccountId) throws                            // deletes accounts/<id>/ fully
  public func directory(for id: AccountId) -> URL }
public enum Migration03 {
  public enum Outcome: Equatable, Sendable { case fresh, alreadyMigrated, archived(removedSecrets: Int) }
  public static func run(dataDirectory: URL, role: BrainRole) throws -> Outcome }
```
- **Binding rules:** an install is bound to at most one account. An account is bound to at most one install (the
  owner's one phone; widened later). Binding a bound account throws `alreadyBound`.
- **Migration:**
  1. Copy every legacy file except `credentials.json`, `session.json` and `push-tokens.json` into
     `legacy-0.2.migrating/`, then rename it to `legacy-0.2/`.
  2. Write the `signin.json` block history into `gate.json` as the IP history (C reads it through B's
     `GateBook.seed`).
  3. Delete the three secret files and every legacy original.
  4. Write `accounts.json` = `[]` last. Its presence means done.
  - Production and sandbox migrate the same way.
  - `apns-key.json` stays at the root.

- [ ] Write the tests:
  - `createRespectsRoleMax` (sandbox: the second create is `.full`; production: the sixth);
  - `sandboxAccountsAreTest`;
  - `bindOneToOne`;
  - `removeLeavesNoFiles`;
  - `sealedRoundTrip`;
  - `tamperedCiphertextIsUnreadable`;
  - `aadBindsAccount` (A's file copied into B's directory fails to open);
  - `noPlaintextOnDisk` (grep the directory for the email);
  - `migrationFrom0215`;
  - `migrationCrashMidMoveReruns` (fault injection at every step);
  - backup globs: every `accounts/*/` secret file matches an exclude glob in **both** config.yamls (reads E's files;
    it fails until E lands, which is fine).
- [ ] Implement. Commit `feat(brain): account store, sealed credentials, 0.3 migration`.

**Review Focus:**
- AES-GCM nonces are random per seal, with no reuse.
- The data key is never written unwrapped.
- Every write goes through `OwnerOnlyFile`.
- The migration is idempotent, and no secret is left in `legacy-0.2/`.

### Task 2 (Lane B): Shared ChargePoint gate

**Files:**
- Create in `brain/Sources/BrainCore/Gate/`: `ChargePointGate.swift`, `GatePolicy.swift`, `GateBook.swift`,
  `DataDomeBreaker.swift`.
- Test: `brain/Tests/BrainCoreTests/ChargePointGateTests.swift`, `DataDomeBreakerTests.swift`

**Produces:**
```swift
public struct GatePolicy: Sendable {                   // §4; constants per role, never options
  public static func forRole(_ r: BrainRole) -> GatePolicy
  public let callsPerSecond: Double, burst: Int        // prod 2 / 4; sandbox 1/3 / 2
  public let signInsPerHour: Int, signInSpacing: TimeInterval   // prod 10 / 60 s; sandbox 3 / 60 s
  public let sandboxSignInsPerDay: Int?                // sandbox 6
  public let holdLadder: [TimeInterval] }              // 600 … 7200 doubling
public actor ChargePointGate {
  public init(policy: GatePolicy, book: GateBook, clock: any BrainClock)
  /// Wraps one account's transport: every call waits for its lane's turn (`GateLane.current`), and a reply's
  /// DataDome 403 (`cpIsDataDomeBlock`) trips the breaker.
  public nonisolated func transport(_ base: @escaping CpClient.Transport, account: AccountId) -> CpClient.Transport
  /// Before a password sign-in: nil = go; otherwise when the next one may try.
  public func admitSignIn(account: AccountId, background: Bool) -> Date?
  public func recordSignIn(account: AccountId, at: Date)
  public func applyRelayedHold(_ hold: IpHold)          // from the other instance (Task 4 relay)
  public var ipHold: IpHold? { get }                    // own or relayed, whichever ends later
  public var status: GateStatus { get }                 // callsLastMinute, signInsThisHour, signInCap
  public func staggerOffset(account: AccountId, period: TimeInterval) -> TimeInterval }
public enum GateRefusal: Error { case held(until: Date) }   // thrown by the wrapped transport for lane 3–4 in a hold
public struct GateBook { public static func load(at: URL) throws -> GateBook; public static func seed(... legacy) }
```
- **Semantics:**
  - Lane 1 skips the queue.
  - Lanes 1–2 get one try per hold step.
  - In the sandbox, a relayed production hold refuses **every** lane.
  - `gate.json` keeps the brain-wide sign-in history and the breaker step across restarts.

- [ ] Write the tests with a manual clock:
  - `laneOrder`;
  - `laneOneNeverWaitsBehindLower`;
  - `paceHoldsTwoPerSecond`;
  - `sandboxPace`;
  - `brainWideSignInCapAndSpacing`;
  - `breakerHoldsBackgroundForAll`;
  - `breakerLadderDoubles`;
  - `laneOneGetsOneTryPerStep`;
  - `relayedProductionHoldStopsSandboxEntirely`;
  - `gateBookSurvivesRestart`;
  - `unsetLaneIsBackground`;
  - `staggerSpreadsFiveAccounts`.
- [ ] Implement. Commit `feat(brain): shared ChargePoint gate and DataDome breaker`.

**Review Focus:**
- No starvation of lane 2 under lane-1 load.
- A cancelled waiter leaves the queue.
- The breaker can't be reset by a restart.

### Task 3 (Lane C): Engine: AccountRuntime, AccountHost, routes

**Files:**
- Rename `Runtime/BrainRuntime*.swift` to `Runtime/AccountRuntime*.swift`. The type is renamed, and its init takes an
  `AccountContext`.
- Create: `Runtime/AccountContext.swift`, `Runtime/AccountHost.swift`, `Runtime/SandboxRules.swift`,
  `API/BrainAPI+Accounts.swift`, `API/BrainAPI+Phone.swift`, `API/AccountDTO.swift`.
- Modify:
  - `CpReadCall.swift` and `CpActionCall.swift`: wrap each send in `GateLane.$current.withValue(...)`;
  - `ReadSchedule.swift`: the sandbox has no idle reads, its own run cadence, and the stagger;
  - `SignIn/SignInMachine.swift`: ask `admitSignIn` before a password sign-in;
  - `Push/PushCenter.swift`: tokens per account directory, the key at the root;
  - `CommandQueue.swift`: one per account;
  - `BrainServer.swift`, `main.swift`, `BrainVersion.swift` (0.3.0).
- Test: the existing suites move to `AccountRuntime` unchanged. New tests: `AccountHostTests.swift`,
  `PhoneRoutesTests.swift`, `AccountRoutesTests.swift`, `SandboxRulesTests.swift`.

**Consumes:** Task 1's `AccountStore`, `SealedCredentialStore`/`CredentialVault`, `MasterKey`, `Migration03`, and
Task 2's `ChargePointGate`, `GatePolicy`. Until those land, use stubs behind the Task 0 types.

**Produces (HTTP, bearer as today; the fixtures are the shapes):**
- **Admin:**
  - `GET /v1/brain`;
  - `PUT /v1/ip-hold {until, source}` → 204;
  - `GET /v1/accounts` → `{accounts:[AccountSummary]}`;
  - `POST /v1/accounts {nickname}` (1–40 chars) → 201 `AccountSummary`, or 409 `accounts-full`;
  - `PATCH /v1/accounts/{id} {nickname?, paused?}` → 200;
  - `DELETE /v1/accounts/{id}` → 204 (it stops the runtime: an in-flight call finishes, the queue drains as dropped,
    then the store removes it);
  - `DELETE /v1/accounts/{id}/bindings/{installId}` → 204.
- **Per account:** `/v1/accounts/{id}/{snapshot, requests, command, credentials, locations, settings,
  push/register}` take today's bodies and replies. An unknown id is 404 `{"error":"unknown-account"}`.
- **Phone:** the same set under `/v1/phone/…`, resolved from `X-Hearth-Install`.
  - A missing or bad header is 400. No binding is 409 `not-bound`.
  - `watchOnlyOff` needs `"confirmed":true` (else 400).
  - `GET /v1/phone/link`, `POST /v1/phone/link`, `DELETE /v1/phone/link`. An account that is already bound is 409
    `account-bound`.
- **Legacy** `/v1/{…}`: the account bound first (the oldest `boundAt`). With none, 409 `not-bound`.
- **Paused:** every acting command, and every ChargePoint call, is 423 `{"error":"paused"}`. Snapshot and requests
  still answer.
- **Sandbox rules** (`SandboxRules`):
  - no idle reads;
  - run cadence 60 s / 10 s;
  - `autoOn` expires at 45 min (logged `autoOff`, source `brain`);
  - a run ends at 3 h;
  - no background re-sign-in outside a run.

- [ ] Write the tests first:
  - `phoneRoutesNeverCrossAccounts` (two installs, two accounts, every route);
  - `unknownInstallIsNotBound`;
  - `selfLinkCreatesAndBinds`;
  - `relinkBoundAccountRefused`;
  - `legacyRoutesUseFirstBound`;
  - `pausedRefusesActs`;
  - `removeStopsRuntimeAndDeletes`;
  - `watchOnlyOffNeedsConfirmOnPhoneRoute`;
  - `sandboxNoIdleReads`;
  - `sandboxAutoExpires`;
  - `everyCallCarriesALane` (the stub transport asserts `GateLane.current` was set explicitly at every call site);
  - `adminRepliesHoldNoSecrets`;
  - `installIdRedacted`.
- [ ] All existing brain tests stay green (the renamed suites, the same totals plus the new tests). Commit
  `feat(brain): 0.3.0 multi-account engine with phone and account routes`.

**Review Focus:**
- No shared mutable state between runtimes except the gate, the registry and the HTTP client.
- An account removed mid-command leaves no half-written files.
- Stop and drain order at SIGTERM across N runtimes stays under 9 s.

### Task 4 (Lane D): HA integration, two instances and accounts

**Files:**
- Modify: `const.py`, `config_flow.py`, `views.py`, `api.py`, `coordinator.py`, `__init__.py`, `sensor.py`,
  `binary_sensor.py`, `entity.py`, `alerts.py`, `manifest.json` (0.3.0), `strings.json`, `translations/en.json`.
- Create: `instances.py` (slug → instance, entry lookup), `fingerprints.py` (M2), `relay.py` (M3).
- Test: `ha/tests/test_instances.py`, `test_phone_views.py`, `test_admin_views.py`, `test_fingerprints.py`,
  `test_relay.py`, and extend `test_config_flow.py` and `test_views.py`.

**Consumes:** Task 0's fixtures and Task 3's routes.

**Produces:**
- **Discovery:**
  - `_ADDON_FULL_SLUG` accepts `(<8hex>|local)_hearth_brain(_sandbox)?`;
  - the unique id is `hearth_brain` or `hearth_brain_sandbox` (production's unique id is unchanged, so the existing
    entry stays);
  - `wrong_addon` is still refused within each instance;
  - each entry keeps its own `allowed_users`. The sandbox entry's first allowlist is the confirming admin.
- **Views** (`requires_auth`, `is_allowed` per entry):
  - `/api/hearth_brain/{instance}/{snapshot,requests,command,credentials,locations,settings,push}`, with `{instance}`
    ∈ {`production`, `sandbox`}. Anything else is 404. The unprefixed views are production.
  - `/api/hearth_brain/{instance}/phone/{…same…, link}`. The phone sends `X-Hearth-Install`; the integration strips
    every incoming `X-Hearth-*`, validates the UUID (else 400) and forwards `X-Hearth-Install` and `X-Hearth-User`.
  - `/api/hearth_brain/{instance}/admin/{brain, accounts, accounts/{id}, accounts/{id}/bindings/{installId},
    accounts/{id}/<per-account route>}`. Path params are validated against the `AccountId` regex and a UUID, and
    query keys against today's allowlists.
  - The brain's 404 on a phone route is relayed as 501 `brain-too-old`. 423 and 501 join the passed-through
    refusals.
- **Fingerprints (M2):** on any credentials POST to either instance (phone, account or legacy):
  - parse `email`;
  - take the HMAC under a key in `.storage/hearth_brain.accounts`;
  - refuse with 409 `account-in-other-instance` when the other entry holds it;
  - record it against `(entry, accountId)` after the brain's 204;
  - drop it on credentials DELETE and on account removal.
  - The body is still forwarded byte for byte and never logged.
- **Relay (M3):** each coordinator polls `GET /v1/brain` every 15 s. A held `ipHold` whose source is the polled
  instance is `PUT /v1/ip-hold` to the other entry.
- **Entities:**
  - one HA device per account (`<instance> · <nickname>`), with a status sensor, last seen and a Paused binary
    sensor;
  - the existing production entities follow the first-bound account;
  - alerts per `(instance, accountId)`, notification id `hearth_brain_<instance>_<accountId>`.
- [ ] TDD:
  - `sandboxDiscoveryMakesSecondEntry`;
  - `instancesNeverCrossRoute`;
  - `unprefixedIsProduction`;
  - `spoofedInstallHeaderStripped`;
  - `badInstallIdIs400`;
  - `notAllowlistedIs403PerEntry`;
  - `brainTooOldOnPhoneRoute`;
  - `fingerprintRefusesCrossInstance`;
  - `fingerprintClearedOnForget`;
  - `holdRelaysToOtherInstance`;
  - `noSecretsLogged` (the email, password, installId and fingerprint key);
  - CI on both HA versions, with ruff and mypy --strict.
- [ ] Commit `feat(ha): two brain instances, per-account views, cross-instance guards`.

**Review Focus:**
- The path-param validation (no `..`, no extra segments).
- The allowlist is checked against the instance's own entry.
- The fingerprint check can't be skipped through the legacy or account routes.

### Task 5 (Lane E): Sandbox add-on packaging and the promotion gate

**Files:**
- Create: `ha/hearth_brain_sandbox/{config.yaml, DOCS.md, icon.png}`.
  - Same `image:`, `slug: hearth_brain_sandbox`, name "Hearth Brain (sandbox)", the same `backup_exclude` plus the
    new globs, `environment: {HEARTH_BRAIN_ROLE: sandbox}`, and no read-rate options.
- Create: `ha/releases/README.md`, `scripts/brain-promote.sh`.
- Modify:
  - `ha/hearth_brain/config.yaml`: `environment: {HEARTH_BRAIN_ROLE: production}`, and the new excludes
    `accounts/*/credentials.sealed*`, `accounts/*/dek.wrapped*`, `accounts/*/session.json*`,
    `accounts/*/push-tokens.json*`, `accounts/*/brain.sqlite*`, `master.key*`. The version is **not** bumped here.
  - `ha/deploy.sh`: copies both add-on directories.
  - `.github/workflows/brain.yml`.
- Test: `ha/tests/test_deploy.py` (extend), `ha/tests/test_addon_configs.py`, and a CI job `promotion-gate`.

**Produces:**
- **Pass record** `ha/releases/<v>.json`:
  `{"version","imageDigest":"sha256:…","sandboxE2E":"passed","runAt":"<ISO>","runner":"brain-e2e.sh","checks":[{"name","result"}]}`.
- **CI:**
  - the version check now compares the **sandbox** config.yaml with `BrainVersion.current`;
  - `promotion-gate` fails when production's version has no record, or when the record's digest differs from GHCR's
    digest for that tag;
  - the publish job is unchanged (one image, tag = the sandbox version).
- **`scripts/brain-promote.sh <v>`:** checks the record, then edits production's config.yaml version only. The commit
  is `chore(brain): promote <v> to production`.
- [ ] TDD:
  - `promotionGateRefusesUntested`;
  - `promotionGateRefusesDigestMismatch`;
  - `bothConfigsShareImage`;
  - `roleEnvPinned`;
  - `excludesCoverAccountSecrets`;
  - `deployCopiesBoth`.
  - Verify the add-on schema's `environment` key against the HA add-on docs before relying on it. If it isn't
    allowed, use an image `ARG`-free path: the start script maps slug → role from `$HOSTNAME`, with a missing or
    unknown value meaning sandbox.
- [ ] Commit `feat(addon): sandbox instance and the promotion gate`.

**Review Focus:**
- A user option can never flip the role.
- Production can't advance past an unrecorded version, even by editing config.yaml by hand.

### Task 6 (Lane F): Dashboard, production and sandbox pages

**Repo:** rlchandani/ha-dashboard, worktree `feat/brain-multi-account`.

**Files:**
- Modify: `src/app/brainRoute.tsx` (add `/brain-sandbox`), the router and `MoreSheet.tsx`;
  `src/pages/brain/{brainApi.ts, brainTypes.ts, BrainContext.tsx, BrainPage.tsx, BrainHeader.tsx}`.
- Create: `src/pages/brain/{BrainAccountsCard.tsx, BrainIpCard.tsx, AccountPicker.tsx, brainInstance.ts}` and their
  tests.

**Consumes:** Task 0's fixtures (copied into `src/pages/brain/__fixtures__/wire-0.3/`; a test diffs them against the
hearth-ios copy at the pinned commit) and Task 4's views.

**Produces:**
- `brainInstance.ts`: `type BrainInstance = 'production' | 'sandbox'` and `apiBase(instance)` →
  `/api/hearth_brain/{instance}`.
- **The page takes an instance:**
  - Sandbox: the header "SANDBOX · test account" with an amber band, plus the title prefix.
  - Production: "Production".
  - The Accounts card shows the nickname, phone model, state, last seen and counts. It has no email field.
  - Add, Pause/Resume, Unlink phone, and Remove (ConfirmDialog: "Deletes its saved ChargePoint sign-in").
  - The Home IP card: calls and min, sign-ins against the cap, and the IP hold.
  - The selected account drives the existing cards through the account routes.
- [ ] TDD:
  - each page calls only its instance's base;
  - the sandbox band always renders;
  - the accounts list never renders an `email` key even if one is present;
  - Remove asks to confirm;
  - Add shows `accounts-full`.
  - Then `pnpm test`, build and typecheck.
  - A real render with fixtures for both pages goes to the owner for sign-off before the PR.
- [ ] Commit `feat: Hearth Brain production and sandbox pages with accounts`.

**Review Focus:**
- It's impossible to act on production from the sandbox page (and the reverse).
- The labels are unmistakable on a phone-sized screen.

### Task 7 (Lane G): iPhone, full account control through HA

**Files:**
- Modify:
  - `HearthCore/Sources/HearthCore/HaBrain.swift`, `HaBrainPush.swift`, `HaBrainTarget.swift`: an instance-aware
    base, the phone routes, the `X-Hearth-Install` header and the legacy fallback on `brain-too-old`;
  - `HearthKit/Sources/HearthKit/CpBrainCommand.swift`, `CpBrainMode.swift`, `CpBrainSnapshotRead.swift`;
  - `Shared/CpBrainCommands.swift`, `Shared/CpBrainPlugRefresh.swift`;
  - `Hearth/Settings/ChargePointPage.swift`;
  - `project.yml`: Info.plist `HearthBrainInstance` = `production` in Release and `sandbox` in Debug.
- Create:
  - `HearthCore/Sources/HearthCore/HaBrainAccount.swift` (link, settings, credentials and location calls);
  - `Hearth/Settings/CpBrainAccountSection.swift`, `CpBrainSignInSheet.swift`, `CpBrainLocationSheet.swift`.
- Test: `HearthCore/Tests/HearthCoreTests/HaBrainAccountTests.swift` and `HaBrainInstanceTests.swift`, extend
  `HearthKit/Tests/HearthKitTests/CpBrainModeTests.swift`.

**Consumes:** Task 4's views and Task 0's fixtures (copied into the HearthCore test resources, with a diff test).

**Produces:**
```swift
public enum HaBrainInstance: String, Sendable { case production, sandbox
  public static var bundled: HaBrainInstance }   // Info.plist; missing → .sandbox in DEBUG, .production in RELEASE
public enum HaBrainLink: Sendable, Equatable { case bound(accountId: String, nickname: String)
  case unbound(accounts: [(id: String, nickname: String)], canCreate: Bool), brainTooOld }
extension HaClient {
  func brainLink(_ i: HaBrainInstance, install: String) async throws -> HaBrainLink
  func brainLinkCreate(_ i: HaBrainInstance, install: String, nickname: String, model: String, appVersion: String) async throws
  func brainLinkPick(_ i: HaBrainInstance, install: String, accountId: String, model: String, appVersion: String) async throws
  func brainSaveCredentials(_ i: HaBrainInstance, install: String, email: String, password: String) async throws
  func brainForgetCredentials(_ i: HaBrainInstance, install: String) async throws
  func brainSettings(_ i: HaBrainInstance, install: String, _ patch: CpBrainSettingsPatch) async throws
  func brainLocations(_ i: HaBrainInstance, install: String, lat: Double, lon: Double) async throws -> [CpBrainLocation]
  // the existing snapshot, command and push calls gain (instance, install)
}
```
- **UI (brain mode), Settings → ChargePoint:**
  - unbound: "Set up ChargePoint on Hearth Brain", which creates "Main" or picks an account;
  - bound: Auto, accept mode, alerts, location (MapKit search → brain sites → set), watch-only (turning it off needs a
    confirm dialog and sends `confirmed:true`), and the sign-in row (save, change, forget, sign in now).
  - The password lives only in the sheet's `@State` and is cleared on dismiss. It is never logged, cached or put in
    the Keychain.
  - States: watch-only, paused ("Paused on the Brain page"), not bound and brain-too-old (the legacy behaviour).
  - A mock goes to the owner for sign-off before any screen is built.
- [ ] TDD:
  - `instanceFromInfoPlist`;
  - `releaseDefaultsToProduction`;
  - `phoneRoutesSendInstallHeader`;
  - `brainTooOldFallsBackToLegacy`;
  - `watchOnlyOffSendsConfirmed`;
  - `credentialsBodyNeverLogged`;
  - `fixturesDecode`.
  - Then the full HearthCore and HearthKit `swift test`, the Release simulator build, and a Simulator QA **against
    the sandbox only**.
- [ ] Commit `feat(ios): full Hearth Brain account control from Settings`.

**Review Focus:**
- A Release build can't reach the sandbox, and a Debug build can't reach production by default.
- The password never leaves the sheet except in the one POST.

### Task 8 (Lane H): Test and QA retarget to the sandbox

**Files:**
- Create: `scripts/brain-e2e.sh`, `scripts/brain-e2e/checks/*.sh`, `docs/BRAIN-TESTING.md`.
- Modify: `AGENTS.md` (the testing section).

**Consumes:**
- Task 4's `/api/hearth_brain/sandbox/admin/*` and phone routes, with the HA token from the Keychain
  (`hearth-ha-token`);
- the Supervisor `/addons/local_hearth_brain_sandbox/info` for the version and image digest;
- Task 5's pass-record schema.

**Produces:**
- **`scripts/brain-e2e.sh [--write-record]`.** It **refuses** any instance but `sandbox`, and refuses when
  `GET …/sandbox/admin/brain` says `role != sandbox`.
  - **Checks:**
    1. health and version;
    2. the account exists and is `test`;
    3. isolation probe: a random install gets `not-bound`;
    4. sign-in state, with no sign-in unless it is signed out;
    5. `checkPlugs`;
    6. location search;
    7. settings round trip;
    8. watch-only off (confirmed) → join → leave → watch-only on;
    9. Auto on → off;
    10. no secrets in the sandbox log (`/addons/…/logs` grep for the email);
    11. production untouched: the production `GET /v1/brain` sign-in count is unchanged across the run.
  - `--write-record` writes `ha/releases/<v>.json`.
- **`BRAIN-TESTING.md`:** the rules.
  - Only the sandbox; never production's accounts; at most 2 E2E runs an hour.
  - Stop on any DataDome hold.
  - How to bind the Simulator's install to the sandbox test account.
- **AGENTS.md:** "All automated and Simulator brain testing targets the sandbox. Production is touched only by the
  owner and by `brain-promote.sh`."
- [ ] TDD: run the script with a fake HA (a `python -m http.server`-style stub under `scripts/brain-e2e/test/`). It
  must refuse production, refuse a non-sandbox role, fail on a leaked email, and write a valid record. Run it with
  shellcheck.
- [ ] Commit `test: sandbox-only live E2E and the pass record`.

**Review Focus:** there's no flag that points the script at production. The record is written only when every check
passed.

### Task 9: Release and migration, with the owner (spec §8 order)

- [ ] **Step 1.** Merge D and F (and A, B, C and E, with the production config.yaml still 0.2.15). CI publishes
  image 0.3.0. Run `ha/deploy.sh`, restart HA, and confirm production still works on 0.2.15 with the phone
  unchanged.
- [ ] **Step 2.** The owner installs the sandbox add-on and confirms the second entry. On `/dashboard/brain-sandbox`:
  Add account "Test" and re-enter the test password. Production stays watch-only with Auto off.
- [ ] **Step 3.** `scripts/brain-e2e.sh --write-record` against the sandbox. Commit the record.
- [ ] **Step 4.** Merge G and publish the TestFlight. The owner installs it, and the phone keeps the legacy route
  (`brain-too-old`).
- [ ] **Step 5.** `scripts/brain-promote.sh 0.3.0`, PR, Codex, merge, deploy, update production.
  - Check the add-on log for "Migrated 0.2 data: N secret files removed, 0 accounts".
- [ ] **Step 6.** On the owner's phone: Set up → "Main" → MAIN sign-in → location. Watch-only stays on until the
  owner turns it off.
- [ ] **Step 7.** After 24 h on the phone routes, 0.3.1 removes the legacy routes (sandbox first, then promoted the
  same way).
