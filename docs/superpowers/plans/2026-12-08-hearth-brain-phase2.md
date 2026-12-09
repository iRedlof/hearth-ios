# Hearth Brain — Phase 2 (the brain acts) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** the brain joins, leaves, accepts, snoozes, rejoins and answers "still / done" on the owner's ChargePoint
waitlist, and runs Auto exactly as the iPhone does. Everything is driven from the dashboard, everything is logged,
and watch-only stays the default until the owner turns it off.

**Architecture**
- **Reused code.** HearthCore keeps the single source of truth for the rules: `cpAutoDecide`, the phase permits, and the
  reply classification. The rules that are private today move into HearthCore as pure public functions, so the iPhone
  and the brain share them.
- **What the brain adds:**
  - a settings store (location, accept mode, alerts, watch-only);
  - a run store (`CpRun` wire plus owner metadata);
  - an action executor: preflight re-read → permits → `CpClient` call through the brain's no-redirect, jar-aware
    transport → classify → request steps;
  - Auto, driven from each read.
- **The HA integration** forwards the new routes and raises HA notifications for alerts.
- **The dashboard** enables the buttons and settings and adds a location picker.

**Tech Stack:** as Phase 1 (Swift 6.4 / Hummingbird 2 / SQLite.swift; HA 2026.10 integration; React 19).

**Spec:** `docs/superpowers/specs/2026-12-07-cp-brain-design.md` (§5.3 runs/commands/Auto, §5.6 dashboard, §6 Phase 2).
**Phase 1 plan and ledger:**
- `docs/superpowers/plans/2026-12-07-hearth-brain-phase1.md`
- rulings R1–R19 in `hearth-task-artifacts/harmony/analysis/brain-phase1-rulings.md`

## Owner decisions (2026-12-08)
- **Go-ahead.** "yes proceed with all": Phase 2 may act on the real account.
- **Location.** Phase 2 runs from the dashboard. Location and accept mode are therefore set on the dashboard (Task 3).
  Phase 3 adds the phone as a second source.

## Global Constraints

**Safety**
- **Watch-only.**
  - It stays ON by default.
  - The owner turns it off on the dashboard: the toggle needs a ConfirmDialog, and the change is logged as a request.
  - While it is on, every acting command answers 409 `{"error":"watch-only"}`, and Auto takes no step. The runtime
    gate and the API gate are both kept.
- **Single run and double acts (spec §5.3, Phase 1 R-note).** At most one run.
  - Every run start shows the dashboard notice "Turn Auto off in Hearth on your iPhone while the brain runs".
  - Phase 3 replaces this with the phone's stand-down.
- **Lockout guarantees from Phase 1 are untouchable.** Every password sign-in still goes through SignInMachine. A 401
  on the portal host (accept/snooze/unsnooze/still/done) is `lapse(.portal)` and signs in at once, within the cap.
- **Transport.** Every ChargePoint call uses the brain's jar-aware `cpNoRedirectTransport` path, as `CpReadCall` does
  today. Never use `CpClient.urlSessionTransport` and never use `CpOwnedRuntime`, which owns its own session.
- **No secrets** in events, logs, API replies or commits (Phase 1 redaction applies to all new fields).

**Request lifecycle and log**
- **Lifecycle:**
  - Acting commands go through the durable receive (row before 202).
  - Every ChargePoint call is a step.
  - The outcome follows the iPhone's classification: refused, uncertain and finished map to failed, failed and
    finished.
- **Credential saves are request rows** (Task 0). Phase 1 gap: "log every request".

**Commands and payloads**
- **Commands and their wire names:** `join`, `leave`, `accept`, `snooze`, `rejoin`, `still`, `done`, `autoOn`,
  `autoOff`, `watchOnlyOn`, `watchOnlyOff`.
  - These match `StoreVocabulary` and `brainTypes.ts` `CommandKind`.
  - `snooze` takes `minutes`, one of 15, 30 or 60 (`CP_AUTO_SNOOZE_SECONDS` = 3600 for Auto).
- **Join needs a saved location.** Without one, the API answers 409 `{"error":"no-location"}`. The body is
  `cpJoinBody(location)`, exactly as the iPhone sends it.

**Read cadence (spec §5.3)**
- No run: Phase 1's schedule.
- Run active and in line: map `user_status` every 30 s.
- From 3 min before a known deadline until it passes: every 5 s.
- Both rates are add-on options (`active_read_seconds` 30, `deadline_read_seconds` 5) with schema bounds 5–300 and
  2–60.

**Auto**
- Auto uses `cpAutoDecide` with the saved accept mode. The default is `rightAway`, the iOS default (ruling P1).
- `chargerKnown` comes from the offer, via `cpChargerKnown`.
- Plug-aware hold is out of scope for Phase 2 (ruling P2).

**Housekeeping**
- Add-on version `0.2.0`, with config.yaml and `BrainVersion.current` in step. Integration version `0.2.0`.
- No Co-Authored-By. Conventional commits. Every PR waits for the Codex review.
- Opus SME implementer and opus reviewer per task.

## Rulings made while writing the plan
- **P1:** the accept mode defaults to Right away, the iOS default. — The owner set it on iOS. — Cost if wrong: one
  dashboard toggle.
- **P2:** Phase 2 has no plug-aware hold (`cpPlugHold`), because the brain has no car-at-charger input yet. Ledgered
  for Phase 3/4. — Keeps scope. — Cost if wrong: Auto may snooze while plugged in. The owner is present for Phase 2
  tests.
- **P3:** the location is picked on the dashboard from stations near HA's `zone.home`, through the public stations
  read (no session needed). A search box takes a lat/lon from another HA zone. — The brain has no MapKit, and HA zones
  are the owner's places. — Cost if wrong: an extra picker step.
- **P4:** interim alerts until Phase 3 pushes arrive. The integration creates an HA persistent notification for every
  brain alert, and optionally calls a notify service chosen in the integration options (for example
  `notify.mobile_app_<phone>`). — The owner wants to hear "immediately" (spec goal 1). — Cost if wrong: one extra
  notification channel.
- **P5:** the permits and reply-classification rules move from private `CpStateStore` / `CpOwnedRuntime` code into
  public pure HearthCore functions, and the iPhone calls them unchanged. — One source of truth. — Cost: a HearthCore
  change, guarded by the iPhone's full test suite and a Release build.

## Review Focus
1. **An offer arrives while watch-only is on.** No accept, no snooze, no ChargePoint action call. The page shows the
   offer and "Watch-only". Test: Task 5, `watchOnlyRunTakesNoAutoStep`.
2. **The portal host answers 401 during an accept.** The brain signs in within the cap, retries the accept once, then
   stops. It never accepts twice. Test: Task 4, `portalLapseDuringAcceptRetriesOnce`.
3. **The preflight re-read shows the offer is gone or already accepted.** The command finishes as failed ("The offer
   was no longer open"), with no ChargePoint action call. Test: Task 4, `preflightRefusesWhenPhaseChanged`.
4. **The brain restarts mid-run.** The run, Auto and the cadence resume from `run.json`. An accept that was in flight
   becomes dropped and is not repeated blindly. The next read decides. Test: Task 5, `runResumesAfterRestart`.
5. **An uncertain reply** (a timeout after sending an accept). Recorded as `failed` with "ChargePoint didn't confirm —
   check the ChargePoint app", followed by an immediate re-read. Never retried automatically. Test: Task 4,
   `uncertainAcceptIsNotRetried`.

---

### Task 0: Phase 1 gaps: credential saves in the request log, and the integration icon

**Files:**
- Modify: `brain/Sources/BrainCore/Runtime/BrainRuntime+Owner.swift` (saveCredentials / forgetCredentials),
  `brain/Sources/BrainCore/Store/StoreVocabulary.swift`
- Create: `ha/custom_components/hearth_brain/brand/icon.png`, `ha/custom_components/hearth_brain/brand/icon@2x.png`
  (from `ha/hearth_brain/tools/`)
- Test: `brain/Tests/BrainCoreTests/CredentialRequestLogTests.swift`, `ha/tests/test_manifest.py`

**Interfaces:**
- Produces: new commands `saveCredentials` ("Saved ChargePoint sign-in") and `forgetCredentials` ("Forgot ChargePoint
  sign-in") in the vocabulary, plus their dashboard titles. Neither row ever carries the email or password.

- [ ] Write the tests:
  - `credentialSaveIsARequestRow`: save → a row `saveCredentials` `finished`, note "Saved; signing in", steps
    `received → saved`. Dump the row and assert the fake email and password are absent.
  - `forgetIsARequestRow`.
  - `brandIconShipsWithTheIntegration`: the files exist and are 256 px and 512 px PNGs.
- [ ] Run them and see them fail. Implement. Run them and see them pass.
- [ ] Commit `feat(brain): credential saves appear in the request log; integration icon`.

### Task 1: Shared rules in HearthCore (permits and reply classification)

**Files:**
- Create: `HearthCore/Sources/HearthCore/CpActionRules.swift`
- Modify: `HearthCore/Sources/HearthCore/CpStateStore.swift:968-992` (call the new function),
  `HearthCore/Sources/HearthCore/CpOwnedRuntime.swift:205-264` (call the classifier)
- Test: `HearthCore/Tests/HearthCoreTests/CpActionRulesTests.swift`

**Interfaces:**
- Produces:
  - `public func cpPermits(_ action: CpOwnedAction, observation: CpObservation, now: Date) -> Bool`
  - `public enum CpActionReply: Sendable, Equatable { case confirmed, refused(String), uncertain(String) }`
  - `public func cpClassifyActionReply(_ action: CpOwnedAction, status: Int?, body: Data?, sentBeforeFailure: Bool) -> CpActionReply`.
    The rule: JSON-boolean `result` and `response.success` for accept/snooze/unsnooze; a 2xx for join/leave/still/done;
    a 401 or 403 before any reply is refused; a failure after sending is uncertain.

- [ ] Write the tests: move or copy the existing permits and reply cases so each is asserted against the new
  functions (e.g. join needs `NOT_QUEUED`, unsnooze needs `PASS`, still/done need a token and a deadline that hasn't
  passed). Run `cd HearthCore && swift test` and see them fail.
- [ ] Implement by moving the bodies verbatim. The iOS call sites call the new functions.
- [ ] Run the full HearthCore and HearthKit `swift test` (totals unchanged plus the new tests), the Release simulator
  build, and Linux CI.
- [ ] Commit `refactor(core): share ChargePoint action permits and reply rules`.

### Task 2: Brain settings and the run store

**Files:**
- Create: `brain/Sources/BrainCore/Runtime/BrainSettings.swift`, `brain/Sources/BrainCore/Runtime/RunStore.swift`
- Modify: `RuntimeFiles.swift`, `BrainSnapshot.swift`, `SnapshotDTO.swift`
- Test: `brain/Tests/BrainCoreTests/BrainSettingsTests.swift`

**Interfaces:**
- Produces:
  - `struct BrainSettings: Codable, Sendable, Equatable { var watchOnly: Bool = true; var location: CpLocation?; var acceptMode: CpAcceptMode = .rightAway; var alerts: CpAlertPrefs }`,
    persisted to `/data/settings.json` (0600, KEPT in backups).
  - `struct RunRecord: Codable, Sendable { var runWire: String; var startedAt: Date; var source: String; var device: String? }`,
    persisted to `/data/run.json` (0600, kept in backups).
  - Snapshot additions:
    - `watchOnly` becomes real;
    - new nullable `location {name, address, chargers}`;
    - new `acceptMode`;
    - `run {active, startedAt, source, state, deadline}`.
- [ ] TDD:
  - the defaults;
  - a round-trip;
  - a corrupt file falls back to watch-only ON, logs once, and never fails open;
  - snapshot keys present, with explicit null.
- [ ] Commit `feat(brain): settings and run store`.

### Task 3: Location discovery

**Files:**
- Create: `brain/Sources/BrainCore/Runtime/BrainRuntime+Location.swift`
- Modify: `BrainAPI.swift` (`GET /v1/locations?lat=&lon=`, `PUT /v1/settings`)
- Test: `brain/Tests/BrainCoreTests/LocationTests.swift`

**Interfaces:**
- Consumes: `cpPublicStationsRequest(cpBounds(lat:lon:))`, `cpOwnedStations`, `cpLocations` (HearthCore).
- Produces:
  - `GET /v1/locations?lat=&lon=` → `{"locations":[{id, name, address, chargers, deviceIds, bounds}]}`.
  - `PUT /v1/settings` with any of `{location, acceptMode, alerts}`. It never sets `watchOnly`: that is a logged
    command.
  - Each settings change is a request row.
- [ ] TDD with stub replies:
  - nearby sites come back;
  - an empty area gives `[]`;
  - lat/lon are validated;
  - saving a location appears in the snapshot and the request log.
- [ ] Commit `feat(brain): location discovery and settings API`.

### Task 4: The action executor

**Files:**
- Create: `brain/Sources/BrainCore/Runtime/BrainActions.swift`, `brain/Sources/BrainCore/Runtime/CpActionCall.swift`
- Modify: `CpReadCall.swift` (the allowed-call list gains the action calls, gated by watch-only), `CommandQueue.swift`
  (carries `BrainCommand.kind` plus `minutes`)
- Test: `brain/Tests/BrainCoreTests/BrainActionsTests.swift`, a `StubChargePoint` extension for the action endpoints

**Interfaces:**
- Consumes:
  - `CpClient.join/leave/accept/snooze(seconds:)/unsnooze/answerStill` through the brain's jar-aware tap;
  - `cpJoinBody`, `cpOfferToken`, `cpPermits`, `cpClassifyActionReply`;
  - `SignInMachine.lapse(.portal | .account)`.
- Produces: `func perform(_ command: BrainCommand) async -> RequestOutcome`.
  1. Preflight re-read of `user_status`.
  2. `cpPermits`. If not allowed, the request fails with a plain note ("The offer was no longer open").
  3. The action call.
  4. Classify. A portal or account 401 goes to `lapse`, then one retry after the sign-in.
  5. A post-action re-read.
  - Every step is recorded.
- [ ] TDD:
  - each command against the stub: the correct endpoint and body;
  - `preflightRefusesWhenPhaseChanged`;
  - `portalLapseDuringAcceptRetriesOnce`;
  - `uncertainAcceptIsNotRetried`;
  - watch-only on means no action call (the runtime gate);
  - no secrets in the steps.
- [ ] Commit `feat(brain): action executor with preflight, shared permits and reply rules`.

### Task 5: Runs and Auto

**Files:**
- Create: `brain/Sources/BrainCore/Runtime/BrainRuntime+Auto.swift`
- Modify: `ReadSchedule.swift` (active cadence), `BrainRuntime.swift` (`step` / `nextWake`), `+Reads.swift` (`observe`)
- Test: `brain/Tests/BrainCoreTests/BrainAutoTests.swift`

**Interfaces:**
- Consumes: `cpAutoDecide`, `cpArmForCommand`, `cpAfterAct`, `cpAfterManual`, `cpRecordAutoFailure`, `cpResumeRun`,
  `cpPauseRun`, `cpRunToWire/FromWire`, `cpSnoozesFrom`, and the snooze-detail read for held phases.
- Produces:
  - **Run start:** on `join`, or on `autoOn` while in line.
  - **Run end** (spec §5.3): Leave, Done, Auto off with no place, charging finished, or 12 h with no waitlist.
  - **Auto steps** are executed through Task 4 with source `auto`, and a manual command pauses Auto's pending step.
  - **Cadence:** 30 s, or 5 s near a deadline.
- [ ] TDD with a manual clock:
  - `autoAcceptsRightAway`;
  - `autoLastTwoMinutesWaits`;
  - `autoSnoozesOnceThenAlertsDriveNow` (the iPhone's sequence);
  - `watchOnlyRunTakesNoAutoStep`;
  - `runResumesAfterRestart`;
  - `manualCommandPausesAuto`;
  - `cadenceTightensNearDeadline`;
  - `twelveHourIdleEndsRun`;
  - a property test: never two accepts for one offer.
- [ ] Commit `feat(brain): runs and Auto driven by the shared engine`.

### Task 6: Commands at the API

**Files:**
- Modify: `APIInput.swift`, `BrainAPI.swift`, `SnapshotDTO.swift`
- Test: `brain/Tests/BrainCoreTests/BrainAPICommandTests.swift` (extend)

**Interfaces:** `POST /v1/command {"command", "source", "requestId", "minutes"?}`.
- **Watch-only on:** acting commands → 409 `watch-only`; `watchOnlyOff` is allowed.
- **No location:** `join` → 409 `no-location`.
- **Invalid `minutes`:** 400.
- **`watchOnlyOn` / `watchOnlyOff`** update the settings and are logged.
- **Snapshot:** `watchOnly` real; the `alert` texts include run outcomes ("Accepted the offer at Bldg 3 · plug in by
  8:52 AM", "Couldn't accept — check the ChargePoint app").

- [ ] TDD for each rule above. Then bump the add-on to `0.2.0` (config.yaml + `BrainVersion`; the version-sync test
  must pass).
- [ ] Commit `feat(brain): acting commands at the API`.

### Task 6b: The phone view (inserted by ruling R22, for Phase 3a)

**Why:** Phase 3a's iPhone app and widgets stop reading ChargePoint and draw from the brain. The brain's snapshot lacks
the waitlist state word, the offer's charger and deadline, plug counts and floors, the charging numbers, Auto on,
snoozes left and the account name. Rather than re-mapping on the phone, the brain builds the SAME HearthCore view
models the phone renders, using the same code, and sends them. One mapping, so the brain and the phone can never
disagree.

**Files:**
- Create: `brain/Sources/BrainCore/Runtime/BrainPhoneView.swift`
- Modify: `BrainSnapshot.swift`, `SnapshotDTO.swift`; the reads in `+Reads.swift` gain the snooze-detail read in held
  phases (Task 5), a public-stations read for plug counts at the saved location every 5 min while a run is active,
  and the charging read if the iPhone has one in HearthCore (otherwise `charging` stays nil, which is ledgered)
- Test: `brain/Tests/BrainCoreTests/BrainPhoneViewTests.swift`

**Interfaces:**
- Produces:
  - snapshot key `phone` with `{state: CpState wire, display: CpSnapshot}`. `CpSnapshot` is already `Codable` in
    HearthCore. `CpState` gets a `Codable` conformance in HearthCore if it lacks one, with iOS behaviour unchanged.
  - `phone` is null until the first read.
  - `phone.version` = 1 so the app can refuse an unknown shape.

- [ ] TDD:
  - for each stub phase (NOT_QUEUED, WAITING #3, ACCEPT_PENDING with charger and deadline, PENDING_PLUG_IN, PASS,
    CHARGING_FAULT), the JSON decodes on the iPhone side into `CpState`/`CpSnapshot` equal to what the iPhone's own
    path would build from the same replies (golden comparison through HearthCore);
  - no secrets.
- [ ] Commit `feat(brain): phone view built with the iPhone's own mapping`.

### Task 7: The HA integration

**Files:**
- Modify: `views.py` (forward `/v1/locations` and `/v1/settings`), `coordinator.py` (refresh straight after a
  command), `sensor.py` (run attributes: active, state, deadline, owned), `config_flow.py` options (notify service),
  `__init__.py` (alert → HA persistent notification + optional notify), `manifest.json` (version `0.2.0`), strings and
  translations
- Test: `ha/tests/test_views.py`, `test_sensors.py`, `test_notifications.py`

- [ ] TDD:
  - the new views are allowlisted, proxied and 503 when the add-on is down;
  - a new alert raises one persistent notification;
  - a repeated alert does not;
  - with the notify option, one service call with the alert text and no secrets;
  - an alert clearing dismisses the notification.
- [ ] CI on both HA versions.
- [ ] Commit `feat(ha): forward settings/locations, alert notifications`.

### Task 8: Dashboard

**Repo:** rlchandani/ha-dashboard (main now includes Phase 1). Work in a new worktree on `feat/hearth-brain-phase2`.

**Files:**
- Modify: `src/pages/brain/BrainActionsCard.tsx` (live buttons), `BrainSettingsCard.tsx` (accept mode, live
  watch-only toggle with ConfirmDialog, location row), `brainApi.ts` (settings, locations, minutes)
- Create: `LocationPicker.tsx`
- Modify: `brainTypes.ts`

- **Buttons:**
  - each is enabled only when watch-only is off and the phase permits it (mirrors the brain's 409 / `no-location`
    answers; the brain stays the authority);
  - destructive ones (Leave, Done) use ConfirmDialog;
  - a pressed button shows "Sent…", then the request's outcome.
- **The run notice** from the Global Constraints shows on run start.
- **Location picker:** sites near `zone.home`, plus other HA zones.
- **The look** follows the approved Phase 1 page.
- [ ] TDD:
  - the buttons follow `watchOnly` and the phase;
  - Snooze sends `minutes`;
  - the watch-only toggle asks to confirm and sends `watchOnlyOff`;
  - the picker saves a location;
  - errors are worded per the Phase 1 copy.
- [ ] `pnpm test` / build / typecheck. Push. PR plus Codex.
- [ ] Commit `feat: Hearth Brain page acts (Phase 2)`.

### Task 9: Release and live test, with the owner present

- [ ] **Merge.** Merge the hearth-ios PR after Codex is clean: CI publishes `0.2.0`. Merge the dashboard PR after Codex
  is clean.
- [ ] **Deploy.** Run `ha/deploy.sh`; the owner updates the add-on, then restarts HA. Deploy the dashboard.
- [ ] **Live checks**, each verified through the add-on log and the snapshot:
  1. Watch-only stays on: pressing Join gives 409 "Watch-only".
  2. The owner sets the location and turns watch-only off.
  3. Join → in line → Leave, with the owner watching the ChargePoint app.
  4. Leave Auto on only if the owner wants a real run.
- [ ] Report the session-lifetime numbers from the Sign-in card (the Phase 1 24 h report).
