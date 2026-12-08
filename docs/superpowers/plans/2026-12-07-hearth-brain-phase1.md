# Hearth Brain — Phase 1 (watch-only) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a Home Assistant add-on that stays signed in to ChargePoint by itself, reads the waitlist, and logs every
request and sign-in. A companion HA integration and the live "Hearth Brain" page in ha-dashboard expose it. It never
acts on the account (watch-only).

**Architecture:**
- **Swift 6 server on Linux** (`brain/` package in hearth-ios):
  - links a new Foundation-only `HearthCore` target split from HearthKit, so it uses the same ChargePoint client and
    parsers as the iPhone;
  - keeps state in SQLite under the add-on's `/data`;
  - serves a small JSON API on the add-on's private network only.
- **Python custom integration `hearth_brain`**:
  - discovered through Supervisor;
  - turns the API into HA entities and authenticated HA views that check the allowlist.
- **ha-dashboard's Brain page** (the approved mock) switches from its fixture to those views.

**Tech Stack:** Swift 6.4 (Linux image `swift:6.4-noble`), Hummingbird 2 (HTTP server), SQLite.swift (SQLite),
Foundation URLSession (FoundationNetworking on Linux), Python 3.14 HA integration with
`pytest-homeassistant-custom-component`, React 19 + Vite (ha-dashboard), GitHub Actions to GHCR (amd64).

**Spec:** `docs/superpowers/specs/2026-12-07-cp-brain-design.md` (this repo). Phase 1 = §6 item 1, plus the §5.4
integration. Phases 2–4 get their own plans.

## Global Constraints

**What the brain may do**
- Watch-only is the only mode in this plan.
  - The brain **never** calls join, leave, accept, snooze, unsnooze, still or done.
  - `POST /v1/command` accepts only `signIn`, and answers `409 {"error":"watch-only"}` to everything else.
- **No test or CI job talks to the real ChargePoint account or the owner's real HA.** Use a stub ChargePoint server and
  pytest-homeassistant.
- Live install (Task 10) happens only after the owner's explicit go-ahead.

**Secrets and logging**
- Never log, store in events, return from the API, or commit: the ChargePoint password, email, `coulomb_sess`,
  `auth-session`, `sessionId`, `ssoSessionId`, the shared secret, or push tokens. A redaction test enforces this
  (Task 4).
- Credentials file: `/data/credentials.json`, mode `0600`. The add-on `config.yaml` has `backup_exclude:` covering
  `credentials.json` and `brain.sqlite*`.

**ChargePoint sign-in**
- Endpoint: `POST https://account.chargepoint.com/account/v2/driver/profile/account/login`.
- Body: `{"deviceData":{"appId":"com.coulomb.ChargePoint","manufacturer":"Apple","model":"iPhone","notificationId":"","notificationIdType":"","type":"IOS","udid":<brain udid>,"version":"6.20.0"},"username":…,"password":…}`.
- `User-Agent: com.coulomb.ChargePoint/6.20.0 CFNetwork/1568.100.1 Darwin/24.0.0`.
- The session is the reply's `sessionId`. The user id is `user.userId`.
- The brain's `udid` is generated once and kept in `/data/device.json`.

**Retries and limits**
- Sign-in retry schedule: 0 s, +20 s, +90 s. After that, every 10 min.
- Hard cap: 5 password sign-ins per rolling hour.
- A 4xx on the login call itself means "credentials rejected": stop retrying, and wait for new credentials or "Sign in
  now".

**Expiry rules** (spec §5.2)
- Map host 401 → sign in at once.
- Account host 401 → record it, and sign in only when an account-host call is due.
- Portal host 401 → sign in at once.
- A 403 whose body contains `datadome` → "blocked".

**Read cadence with no run**
- Map `user_status`: every 300 s.
- Account `profile`: every 1800 s.

**Other values**
- Request outcomes: `finished | failed | dropped`. Command age limit: 120 s. Retention: 90 days, with daily totals kept
  forever.
- Add-on: slug `hearth_brain`, name "Hearth Brain", `arch: [amd64]` (owner's HAOS runs in Synology VMM),
  `discovery: [hearth_brain]`, `hassio_api: true`, no `ports:`, internal API port `8099`.
- HA views: `/api/hearth_brain/snapshot` (GET), `/api/hearth_brain/requests` (GET), `/api/hearth_brain/command`
  (POST), `/api/hearth_brain/credentials` (POST, DELETE). Each view rejects any HA user not on the allowlist with 403.
- Snapshot JSON matches `src/pages/brain/brainTypes.ts` `BrainSnapshot` in ha-dashboard (dates as ISO-8601 strings
  with offset).
- No `Co-Authored-By` trailers. Conventional commit prefixes.
- HearthKit's iOS behaviour must not change: `cd HearthKit && swift test` stays green, and the Release simulator build
  passes.

## Review Focus

1. **Password changed in the ChargePoint app.** The next sign-in gets a 4xx. The brain must stop (not loop toward
   lockout), show "Sign-in rejected — update the password", and count one failed login. Test: Task 3,
   `rejectedCredentialsStopRetrying`.
2. **Brain restarts mid-request** (add-on update or HA reboot). On boot, any request still `received`/`started` becomes
   `dropped` with note "Brain restarted". Test: Task 4, `inFlightRequestsDropOnBoot`.
3. **ChargePoint unreachable** (no internet, DNS failure, timeout). This is a transport error, not a logout: no sign-in
   attempt, and it's counted under errors. Test: Task 5, `networkErrorIsNotALogout`.
4. **Clock change or DST across a day boundary.** "Today" totals use the HA time zone from add-on options, so a request
   at 23:59 and one at 00:01 land in different days. Test: Task 4, `dailyTotalsSplitAtLocalMidnight`.
5. **The add-on is stopped while the integration runs.** Entities go `unavailable` (never stale "Signed in"), and the
   views return 503 `{"error":"brain unreachable"}`. Test: Task 8, `addonDownMakesEntitiesUnavailable`.

---

### Task 1: Split `HearthCore` out of HearthKit

**Files:**
- Modify: `HearthKit/Package.swift`
- Move to `HearthKit/Sources/HearthCore/`: `ChargePointClient.swift`, `ChargePoint.swift`, `ChargePointAuto.swift`,
  `ChargePointFetch.swift`, `CpSessionPolicy.swift`, `CpSnapshot.swift`, `CpSnapshotMapping.swift`,
  `ChargePointView.swift`, `HaClient.swift`, `BeaconTone.swift`, `CpActionOwnership.swift`,
  `Design/HearthTimeFormatter.swift`. Use `git mv`. Add anything else the compiler reports missing, and only
  Foundation-only files.
- Create: `HearthKit/Sources/HearthKit/HearthCoreExport.swift` containing `@_exported import HearthCore`
- Create: `HearthKit/Tests/HearthCoreTests/` and move the tests that cover only moved files there (switch them to
  `@testable import HearthCore`)
- Create: `.github/workflows/brain.yml` (job `hearthcore-linux`)

**Interfaces:**
- Produces: library product `HearthCore`. Its public API is unchanged: `CpClient`, `CpClient.Transport`,
  `cpWaitlistFrom`, `cpStationsFrom`, `cpProfileFrom`, `cpAutoDecide`, `HaError`, …

- [ ] **Step 1:** Add the `HearthCore` target, product and `HearthCoreTests` test target. Make `HearthKit` depend on
  `HearthCore`. Move the files.
- [ ] **Step 2:** Run `cd HearthKit && swift build && swift test`. Expected: same pass count as before the split (record
  both counts in the commit body).
- [ ] **Step 3:** Run the Release simulator build: `xcodebuild build -project Hearth.xcodeproj -scheme Hearth
  -configuration Release -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/dd-release-check -quiet
  CODE_SIGNING_ALLOWED=NO`. Expected: success. Regenerate with XcodeGen if `project.yml` needs the new product.
- [ ] **Step 4:** Add `brain.yml` job `hearthcore-linux`: `container: swift:6.4-noble`, run
  `swift test --package-path HearthKit --filter HearthCoreTests`, trigger on PRs touching `HearthKit/**` or
  `brain/**`.
  - If HearthKit as a whole can't resolve on Linux, give `HearthCore` its own `Package.swift` in
    `HearthKit/Sources/HearthCore/..`.
  - Prefer the simpler option: a top-level `HearthCore/` package that HearthKit depends on by path. **Ruling left to
    the implementer**, recorded in the commit body.
- [ ] **Step 5:** Commit `refactor: split Foundation-only HearthCore from HearthKit`.

### Task 2: ChargePoint password sign-in client (`BrainCore`)

**Files:**
- Create: `brain/Package.swift`: targets `BrainCore` (library), `HearthBrain` (executable) and `BrainCoreTests`. It
  depends on HearthCore by path, plus Hummingbird 2 and SQLite.swift.
- Create: `brain/Sources/BrainCore/ChargePoint/CpPasswordSignIn.swift`
- Create: `brain/Sources/BrainCore/ChargePoint/CpCookieJar.swift`
- Test: `brain/Tests/BrainCoreTests/CpPasswordSignInTests.swift`

**Interfaces:**
- Consumes: `CpClient.Transport` (HearthCore).
- Produces:
  - `struct CpCredentials: Sendable { let email: String; let password: String }`. Its `description` and
    `debugDescription` return `"CpCredentials(redacted)"`.
  - `enum CpSignInResult: Sendable, Equatable { case signedIn(session: String, userId: Int64, cookies: [String: String]); case rejected(httpCode: Int); case blocked; case failed(reason: String) }`
  - `func cpPasswordSignIn(_ c: CpCredentials, udid: String, transport: CpClient.Transport) async -> CpSignInResult`
  - `struct CpCookieJar: Sendable, Codable`: `mutating func absorb(_ r: HTTPURLResponse)` and `var header: String`.
    Keeps `coulomb_sess`, `auth-session` and `datadome`.

- [ ] **Step 1:** Write tests against a fake transport:
  - `signInSuccessReturnsSessionAndUser`: a 200 with `{"sessionId":"S","user":{"userId":42}}` →
    `.signedIn(session:"S", userId:42, …)`. Assert the body has `username`/`password`/`deviceData.udid` and the header
    has the exact User-Agent from Global Constraints.
  - `signIn401IsRejected`: → `.rejected(httpCode: 401)`.
  - `signIn403WithDataDomeIsBlocked`: body `{"url":"https://geo.captcha-delivery.com/…datadome…"}` → `.blocked`.
  - `networkErrorIsFailed`.
  - `credentialsNeverPrint`: `String(describing: creds)` doesn't contain the password or email.
- [ ] **Step 2:** `swift test --package-path brain --filter CpPasswordSignInTests` → FAIL (symbols missing).
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Same command → PASS.
- [ ] **Step 5:** Commit `feat(brain): ChargePoint password sign-in client`.

### Task 3: Sign-in manager (pure state machine)

**Files:**
- Create: `brain/Sources/BrainCore/SignIn/SignInMachine.swift`
- Test: `brain/Tests/BrainCoreTests/SignInMachineTests.swift`

**Interfaces:**
- Produces:
  - `enum CpHost: String, Sendable, Codable { case map, account, portal, login }`
  - `enum SignInHealth: String, Sendable, Codable { case signedIn, signingIn, retrying, rejected, blocked, capped, noCredentials }`
  - `struct SignInMachine: Sendable, Codable`, with:
    - `var health: SignInHealth`
    - `var sessionStartedAt: Date?`
    - `mutating func lapse(host: CpHost, at: Date) -> SignInAction`
    - `mutating func result(_ r: CpSignInResult, at: Date) -> SignInAction`
    - `mutating func signInNow(at: Date) -> SignInAction`
    - `mutating func credentialsChanged(at: Date) -> SignInAction`
  - `enum SignInAction: Equatable, Sendable { case signInNow, signInAt(Date), signInWhenAccountNeeded, none, alert(String) }`
  - Emits events for Task 4 through `var pending: [BrainEvent]`. Drain them after each call.

- [ ] **Step 1:** Write tests. Each uses fixed `Date`s, with t0 = 2026-12-08T09:00:00-08:00.
  - `mapLapseSignsInAtOnce`: `lapse(.map, t0)` → `.signInNow`; one `logout(host: .map, sessionAge:)` event.
  - `accountLapseWaitsUntilNeeded`: `lapse(.account, t0)` → `.signInWhenAccountNeeded`; logout event recorded.
  - `failuresRetryAt20And90Seconds`: `.failed` → `.signInAt(t0+20)`; `.failed` again → `.signInAt(t+90)`; a third
    `.failed` → `.alert("ChargePoint sign-in is failing — use the ChargePoint app")` and `.signInAt(t+600)`.
  - `rejectedCredentialsStopRetrying`: `.rejected(401)` → health `.rejected`, action `.alert("Sign-in rejected — update the password")`.
    Later lapses return `.none` until `credentialsChanged`.
  - `blockedIsItsOwnReason`: `.blocked` → health `.blocked`, retries on the same 20/90/600 ladder.
  - `capFivePerHour`: 5 sign-ins within 60 min; the 6th request → health `.capped`, `.signInAt(first+3600)`.
  - `successRecordsLoginAndSessionStart`: `.signedIn` → health `.signedIn`, `sessionStartedAt == t`, a `login(ok:true)`
    event.
- [ ] **Step 2:** Run → FAIL. **Step 3:** Implement. **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `feat(brain): sign-in state machine with staggered retries and lockout guard`.

### Task 4: Event store (SQLite) and redaction

**Files:**
- Create: `brain/Sources/BrainCore/Store/BrainEvent.swift`, `brain/Sources/BrainCore/Store/EventStore.swift`,
  `brain/Sources/BrainCore/Store/Redactor.swift`
- Test: `brain/Tests/BrainCoreTests/EventStoreTests.swift`, `brain/Tests/BrainCoreTests/RedactionTests.swift`

**Interfaces:**
- Produces:
  - `enum BrainEvent: Sendable, Codable`, with cases:
    - `login(ok: Bool, reason: String?)`
    - `logout(host: CpHost, sessionAge: TimeInterval)`
    - `call(host: CpHost, name: String, code: Int?, ms: Int)`
    - `requestReceived(id: UUID, source: String, command: String)`
    - `requestStep(id: UUID, label: String, detail: String?, tone: String)`
    - `requestFinished(id: UUID, outcome: String, note: String)`
    - `error(String)`
  - `actor EventStore`:
    - `init(path: String, timeZone: TimeZone) throws` — runs the migrations, then **drops in-flight requests on boot**.
    - `func append(_ e: BrainEvent, at: Date) throws`
    - `func requests(filter: String?, limit: Int) throws -> [RequestRow]`
    - `func totals(day: Date) throws -> RequestTotals`
    - `func signInStats(day: Date) throws -> SignInStatsRow`
    - `func callStats(day: Date) throws -> CallStatsRow`
    - `func prune(olderThan: Date) throws`
  - `enum Redactor { static func scrub(_ s: String, secrets: [String]) -> String }`. Every string field goes through
    it before insert.
  - Row types mirror ha-dashboard's `BrainRequest` / `RequestTotals` / `SignInStats` / `CallStats` field names
    exactly.

- [ ] **Step 1:** Write tests:
  - `requestLifecycleFinished`, `requestFailedKeepsSteps`.
  - `inFlightRequestsDropOnBoot`: append `requestReceived`, close, reopen → that row's outcome is `dropped`, note
    "Brain restarted".
  - `dailyTotalsSplitAtLocalMidnight` (TZ America/Los_Angeles; 23:59 and 00:01).
  - `pruneKeepsDailyTotals`.
  - `noSecretEverStored` (in `RedactionTests`): append events whose text contains a known password, session and email.
    Dump every column of every table and assert none of the three strings appears.
- [ ] **Step 2:** FAIL. **Step 3:** Implement with SQLite.swift: tables `events`, `requests`, `request_steps`,
  `sessions`, `daily_totals`, with WAL on. **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat(brain): SQLite event store with restart drops and redaction`.

### Task 5: Reader loop (watch-only)

**Files:**
- Create: `brain/Sources/BrainCore/Runtime/BrainRuntime.swift`, `brain/Sources/BrainCore/Runtime/Clock.swift`
- Test: `brain/Tests/BrainCoreTests/BrainRuntimeTests.swift`, plus a stub at
  `brain/Tests/BrainCoreTests/Support/StubChargePoint.swift`. The stub is an in-memory `CpClient.Transport` scripted
  per URL, with reply shapes copied from HearthKit fixtures.

**Interfaces:**
- Consumes: `CpClient` (HearthCore), `cpPasswordSignIn`, `SignInMachine`, `EventStore`, `cpWaitlistFrom`.
- Produces:
  - `actor BrainRuntime`:
    - `init(store: EventStore, credentials: CredentialStore, transport: CpClient.Transport, clock: BrainClock, udid: String)`
    - `func tick() async` — one scheduling step, driven by the clock in tests.
    - `func run() async` — the production loop.
    - `func signInNow(requestId: UUID) async`
    - `func snapshot() async -> BrainSnapshotDTO`
  - `protocol BrainClock: Sendable { func now() -> Date; func sleep(until: Date) async throws }`
  - `actor CredentialStore` — `/data/credentials.json`, 0600: `save(_:)`, `load()`, `forget()`.

- [ ] **Step 1:** Write tests with the stub and a manual clock:
  - `idleReadsMapEvery5MinAndAccountEvery30`: advance 30 min → 6 map `user_status` calls and 1 account `profile` call,
    each recorded as a `call` event.
  - `mapLapseTriggersImmediateSignInAndRetry`: the map returns 401 → sign-in → the read is retried once → 200.
  - `networkErrorIsNotALogout`: the transport throws `URLError(.notConnectedToInternet)` → no sign-in, one `error`
    event, and `callStats.errors == 1`.
  - `watchOnlyNeverCallsActions`: run 24 h of clock with a waitlist in `ACCEPT_PENDING` → the stub records zero calls
    to join/leave/acceptV2/snoozeV2/unsnoozeTheDriver.
  - `signInNowIsARequest`: `signInNow(id)` → a request row `signIn` `finished`, with steps
    `received → sign in · 200 → finished`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. Roll cookies through `CpCookieJar` and persist the jar (not the
  password) in `/data/session.json`, mode 0600. Once a day at 03:00 local time, call `store.prune(olderThan: now -
  retention_days)`, with test `pruneRunsDaily`. **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat(brain): watch-only reader loop`.

### Task 6: Brain HTTP API and executable

**Files:**
- Create: `brain/Sources/BrainCore/API/BrainAPI.swift`, `brain/Sources/BrainCore/API/SnapshotDTO.swift`,
  `brain/Sources/HearthBrain/main.swift`
- Test: `brain/Tests/BrainCoreTests/BrainAPITests.swift` (Hummingbird's testing module)

**Interfaces:**
- Consumes: `BrainRuntime`, `EventStore`, `CredentialStore`.
- Produces: routes on `0.0.0.0:8099`. Every route requires `Authorization: Bearer <secret>` from `/data/secret`
  (generated on first boot, 32 random bytes, hex). The routes:
  - `GET /v1/snapshot` → `BrainSnapshotDTO`. JSON keys exactly match ha-dashboard `BrainSnapshot`, plus
    `health: SignInHealth` and `watchOnly: true`.
  - `GET /v1/requests?filter=all|failed|dropped&limit=1..500`
  - `POST /v1/command {"command":"signIn","source":"dashboard|iphone","requestId":"<uuid>"}` → 202 with
    `{"requestId"}`. Any other command → 409 `{"error":"watch-only"}`.
  - `POST /v1/credentials {"email","password"}` → 204, and triggers sign-in. `DELETE /v1/credentials` → 204.
  - `GET /v1/health` → `{"ok":true,"version":…}`. This is the only route without the bearer.
- `main.swift`:
  - reads `/data/options.json` (`time_zone`, `retention_days`, `log_level`);
  - publishes Supervisor discovery `POST http://supervisor/discovery` with `{"service":"hearth_brain","config":{"host":<hostname>,"port":8099,"secret":<secret>}}`, using `SUPERVISOR_TOKEN`;
  - starts `BrainRuntime.run()` and the server.

- [ ] **Step 1:** Write tests:
  - `missingBearerIs401`
  - `snapshotMatchesDashboardShape`: decode it into a test struct that mirrors `brainTypes.ts` field-for-field.
  - `nonSignInCommandIs409WatchOnly`
  - `credentialsNeverEcho`: POST credentials, then GET snapshot/requests, and assert neither the password nor the email
    appears in any body.
  - `requestsFilterFailed`
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat(brain): internal JSON API and executable`.

### Task 7: Add-on packaging and image CI

**Files:**
- Create: `ha/hearth_brain/config.yaml`, `ha/hearth_brain/Dockerfile`, `ha/hearth_brain/DOCS.md`,
  `ha/hearth_brain/icon.png` (an ev-station glyph in Hearth colors)
- Modify: `.github/workflows/brain.yml` (add jobs `brain-test` and `brain-image`)

**Interfaces:**
- Produces:
  - image `ghcr.io/iredlof/hearth-brain-amd64:<version>`;
  - `config.yaml` with `image: ghcr.io/iredlof/hearth-brain-{arch}`, version `0.1.0`, and options
    `{time_zone: "America/Los_Angeles", retention_days: 90, log_level: info}`, plus the Global Constraints values.

- [ ] **Step 1:** Dockerfile: multi-stage, `swift:6.4-noble` build (`swift build -c release --static-swift-stdlib
  --package-path brain`) → `ubuntu:24.04` runtime with `libsqlite3-0 ca-certificates libcurl4`. Run as non-root.
  Entrypoint is `/usr/local/bin/HearthBrain`.
- [ ] **Step 2:** CI:
  - `brain-test` runs `swift test --package-path brain` in `swift:6.4-noble`;
  - `brain-image` builds and pushes on `main` when `ha/hearth_brain/config.yaml`'s version changes, using
    `docker/build-push-action` with `GITHUB_TOKEN` `packages: write`.
- [ ] **Step 3:** Verify the build on the PR (image job with `push: false`). Expected: green.
- [ ] **Step 4:** Commit `build(brain): Home Assistant add-on packaging and image CI`.

### Task 8: HA integration `hearth_brain`

**Files:**
- Create: `ha/custom_components/hearth_brain/` with:
  - `__init__.py`, `manifest.json` (domain `hearth_brain`, `config_flow: true`, `iot_class: local_polling`,
    `version: 0.1.0`)
  - `config_flow.py` (`async_step_hassio`, plus an options flow for `allowed_users`)
  - `coordinator.py` (`DataUpdateCoordinator`, `update_interval=15 s`, GET `/v1/snapshot`)
  - `sensor.py`, `binary_sensor.py`, `views.py`, `const.py`, `strings.json`
- Test: `ha/tests/test_config_flow.py`, `ha/tests/test_views.py`, `ha/tests/test_sensors.py`, plus
  `ha/requirements_test.txt` (`pytest-homeassistant-custom-component`)
- Modify: `.github/workflows/brain.yml` (add job `ha-integration-test`)

**Interfaces:**
- Consumes: the add-on API (Task 6) and the discovery payload.
- Produces:
  - **Entities** (all named "Hearth Brain …"):
    - `binary_sensor.hearth_brain_signed_in`
    - `sensor.hearth_brain_waitlist` (state `#2 in line` / `Not in line`)
    - `sensor.hearth_brain_session_age` (minutes)
    - `sensor.hearth_brain_logins_today`, `_failed_logins_today`, `_logouts_today`
    - `sensor.hearth_brain_requests_today`, `_finished_today`, `_failed_today`, `_dropped_today`
    - `sensor.hearth_brain_calls_today`, `_refused_today`, `_blocked_today`, `_errors_today`
    - `sensor.hearth_brain_health`
  - **Views**: the four views from Global Constraints. Each takes the HA user from `request["hass_user"]`; a user not
    in `allowed_users` gets 403; otherwise it proxies to the add-on with the bearer.

- [ ] **Step 1:** Write tests:
  - `test_hassio_discovery_creates_entry`, with `allowed_users` defaulting to the owner of the flow (the user who
    confirms).
  - `test_view_rejects_user_not_allowlisted` (403).
  - `test_view_proxies_snapshot`.
  - `test_credentials_post_not_logged`: use caplog, and assert the password isn't in any record.
  - `addonDownMakesEntitiesUnavailable`: the coordinator fetch raises → entities `unavailable`, views 503
    `{"error":"brain unreachable"}`.
- [ ] **Step 2:** `cd ha && uv run pytest` → FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5:** Commit `feat(ha): hearth_brain integration with allowlisted views`.

### Task 9: ha-dashboard Brain page on live data

**Repo:** `/Volumes/xHome/Github/ha-dashboard-wt-brain`, branch `mock/hearth-brain` (rename it to `feat/hearth-brain`).

**Files:**
- Create: `src/pages/brain/brainApi.ts`, `src/pages/brain/useBrainSnapshot.ts`, `src/pages/brain/SignInForm.tsx`
- Modify: `BrainContext.tsx` (fixture only under `?mock=brain`; otherwise live), `BrainActionsCard.tsx`,
  `BrainSettingsCard.tsx`
- Modify: `deploy/custom_components/ha_dashboard/__init__.py`. Register a second sidebar iframe panel, "Hearth Brain"
  (icon `mdi:ev-station`, path `/hearth-brain`), next to "Home Console", pointing at `/dashboard/brain`. This is the
  owner's chosen URL, so the page is reached as `<HA>/dashboard/brain`. Test: the integration's existing test pattern
  if any, otherwise a pytest asserting both panels register.
- Test: `src/pages/brain/brainApi.test.ts`, extend `BrainPage.test.tsx`

**Interfaces:**
- Consumes: the HA views (Task 8), the SPA's existing HA connection/token, and the entity state change subscription for
  `sensor.hearth_brain_*`.
- Produces:
  - `fetchBrainSnapshot(): Promise<BrainSnapshot>` (parses ISO dates into `Date`)
  - `fetchBrainRequests(filter, limit)`
  - `sendBrainCommand('signIn')`
  - `saveBrainCredentials(email, password)`, `forgetBrainCredentials()`

- [ ] **Step 1:** Write tests:
  - `parsesSnapshotDates`
  - `refetchesOnBrainEntityChange`
  - `actionsDisabledInWatchOnlyExceptSignIn`
  - `signInFormClearsPasswordAfterSubmit`
  - `showsBrainUnreachableOn503`: copy "Hearth Brain isn't answering — check the add-on in Settings → Add-ons".
- [ ] **Step 2:** `pnpm test src/pages/brain` → FAIL. **Step 3:** Implement. **Step 4:** PASS, plus the full
  `pnpm test` and `pnpm build`.
- [ ] **Step 5:** Commit `feat: Hearth Brain page reads the live brain`.

### Task 10: Install on the owner's HA (owner go-ahead required)

**Files:**
- Create: `ha/deploy.sh` — copies `ha/hearth_brain/` to `/Volumes/addons/hearth_brain/` and
  `ha/custom_components/hearth_brain/` to `/Volumes/config/custom_components/hearth_brain/` over the Samba shares,
  refusing if a share isn't mounted (the same pattern as ha-dashboard's `deploy/deploy.sh`).
- Modify: `ha/hearth_brain/DOCS.md` (install steps)

- [ ] **Step 1:** Ask the owner for the go-ahead. Then run `ha/deploy.sh`, and the owner installs the local add-on,
  starts it, and confirms the discovered integration.
- [ ] **Step 2:** The owner enters the ChargePoint email and password on the Brain page. Verify:
  - the Brain page shows Signed in;
  - the request log shows the `signIn` request `finished`;
  - the add-on log tab shows no secret (grep for the email's domain: expected 0 hits).
- [ ] **Step 3:** Deploy the ha-dashboard build with its existing `deploy/deploy.sh`, but only with the owner's OK,
  because main has unrelated uncommitted work. Coordinate first.
- [ ] **Step 4:** Leave it running. After 24 h, report the session lifetimes from the Sign-in card to the owner (the
  "beyond two hours" proof).
