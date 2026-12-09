# Hearth on iPhone uses the Brain — Phase 3a Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** when the owner's Home Assistant has the Hearth Brain integration, Hearth on iPhone (app, widgets, Live
Activity, Shortcuts) stops signing in to ChargePoint. It reads everything from the brain and sends every command to
the brain. The phone's own Auto stands down. Pushes are Phase 3b.

**Architecture**
- **One switch.** A cached "brain mode" verdict lives in the App Group. Every consumer reads it.
- **Reading.** In brain mode, the existing single fetch path, `CpLiveSnapshot.fetchReporting`, reads
  `GET /api/hearth_brain/snapshot` through `HaClient`. It decodes the brain's `phone` view, which is HearthCore
  `CpState`/`CpSnapshot` built by the brain with the iPhone's own mapping (Phase 2 Task 6b). The result is cached in
  the App Group, so the widget and Live Activity render unchanged.
- **Commands.** The single choke point, `CpWidgetOperation`, plus the two direct `setAuto` callers, route to
  `POST /api/hearth_brain/command`.
- **Outside brain mode,** today's path is untouched.

**Tech Stack:** Swift 6, SwiftUI, WidgetKit, AppIntents, ActivityKit; HearthCore/HearthKit packages; XCTest + Swift
Testing.

**Spec:**
- `docs/superpowers/specs/2026-12-07-cp-brain-design.md` §5.4 phone ↔ brain channel and §5.5 the iPhone while the
  brain runs.
- Owner decision: iPhone gets ChargePoint ONLY through the brain; Android unchanged.

**Depends on:** brain 0.2.0 (Phase 2), which provides the snapshot `phone` view (Task 6b) and acting commands (Task 6).
Build against Phase 2's JSON fixtures; live-test only after 0.2.0 is deployed.

## Global Constraints

**Brain mode**
- **Detection.** `GET /api/hearth_brain/snapshot`:
  - 200 → brain mode;
  - 404 → not installed, so the existing path;
  - 403 → "Your Home Assistant user isn’t allowed to use Hearth Brain";
  - 503 → brain mode, but unreachable.
- **Caching.** The verdict is cached in the App Group with its time, and refreshed on app foreground, on Settings open
  and on every fetch.
- **No on-device fallback.** While in brain mode, Hearth never signs in to ChargePoint and never runs on-device Auto.
  When the brain is unreachable, it shows "Hearth Brain isn’t answering — open the ChargePoint app" with the
  `chargepoint://` link (existing `cpExternalOpenTargets`). Owner: iPhone only through the brain.
- **Phone view version.** Decode `phone.version == 1` only. Any other version shows "Update Hearth to use this Hearth
  Brain".

**Commands**
- **Mapping.** iPhone command → brain word: `perform(.join)`→`join`, `.leave`→`leave`, `.accept`→`accept`,
  `.snooze(m)`→`snooze` with `minutes`, `.unsnooze`→`rejoin`, `.still`→`still`, `.done`→`done`,
  `setAuto(true/false)`→`autoOn`/`autoOff`. The source is always `iphone`.
- **requestId** is a lowercase v4 UUID.
- **Acknowledgement (spec §5.4).** After a 202, poll the snapshot every 1 s for that requestId's outcome, for up to
  15 s:
  - finished → done;
  - failed or dropped → its note;
  - timeout → "Hearth Brain didn’t answer — check the ChargePoint app".
- **Error copy** reuses the dashboard's wording:
  - 409 watch-only → "Watch-only: the brain won’t act on your account yet";
  - 409 no-location → "Choose a location on the Hearth Brain page first";
  - 429 → "Too many requests — try again in a moment".

**Stand-down and copy rules**
- **In brain mode, skip all of these:** `CpOwnedRuntime.refresh`, Morning commute's `setAuto`, the
  `CpBackgroundRefresh` scheduling, and the ChargePoint sign-in UI.
- **Existing owner rules still apply:** no raw ids or HTTP codes in UI; no "…" truncation; Face ID on Accept/Leave from
  the Lock Screen (existing intents).
- **iPhone behaviour outside brain mode must not change:** full HearthCore and HearthKit test suites, plus the Release
  simulator build.

**Housekeeping**
- No Co-Authored-By. Conventional commits.
- PR waits for Codex.
- TestFlight via `gh workflow run ios-release.yml -R iRedlof/hearth-ios`.

## Review Focus
1. **The brain becomes unreachable mid-offer.** No on-device action is taken. The card says the brain isn't answering
   and offers the ChargePoint app. Test: Task 3, `unreachableBrainNeverFallsBackToPhone`.
2. **The HA token expires.** `HaAuth` refreshes. A failed refresh shows the existing Home Assistant sign-in prompt, not
   a ChargePoint one. Test: Task 1, `expiredTokenRefreshesOnce`.
3. **Widget and app race.** The widget extension reads the cached phone view; the app writes it. Newer-wins by brain
   `now`. Test: Task 3, `olderBrainSnapshotNeverOverwritesNewer`.
4. **A command from the Lock Screen while the app is closed.** The `LiveActivityIntent` runs in the app process and
   posts to the brain. Test: Task 4, `liveActivityAcceptRoutesToBrain`.
5. **The owner uninstalls the integration.** On the next probe (404), Hearth leaves brain mode and shows the normal
   ChargePoint sign-in. It never keeps stale brain data. Test: Task 2, `integrationRemovedLeavesBrainMode`.

---

### Task 1: `HaClient` brain calls

**Files:**
- Modify: `HearthCore/Sources/HearthCore/HaClient.swift`
- Create: `HearthCore/Sources/HearthCore/HaBrain.swift`
- Test: `HearthCore/Tests/HearthCoreTests/HaBrainTests.swift`

**Interfaces:**
- `public enum HaBrainProbe { case present, notInstalled, notAllowed, unreachable }`
- `public func brainProbe() async -> HaBrainProbe`
- `public func brainSnapshotJson() async throws -> Data`
- `public func brainCommand(_ command: String, requestId: String, minutes: Int?) async throws -> HaBrainCommandReply`,
  where `HaBrainCommandReply` is `accepted(requestId)`, `watchOnly`, `noLocation`, `tooMany` or `refused(String)`.
- Uses the existing auth, refresh and 401 handling.

- [ ] TDD with the existing transport seam:
  - each status maps correctly;
  - `expiredTokenRefreshesOnce`;
  - the body sent matches the brain's shape;
  - no token in errors.
- [ ] Commit `feat(core): Home Assistant calls for Hearth Brain`.

### Task 2: Brain mode verdict

**Files:**
- Create: `Shared/CpBrainMode.swift`, an App Group store holding the verdict and its time
- Modify: app foreground hook, `ChargePointPage` / `SettingsRuntime` load
- Test: `HearthKit/Tests/HearthKitTests/CpBrainModeTests.swift` (pure logic in HearthKit, file I/O behind a protocol)

- [ ] TDD:
  - the probe outcome becomes a verdict;
  - the cache is shared across processes, through an App Group fixture;
  - `integrationRemovedLeavesBrainMode`.
- [ ] Commit `feat: Hearth knows when Hearth Brain runs ChargePoint`.

### Task 3: Reading through the brain

**Files:**
- Modify: `Shared/CpLiveSnapshot.swift` (the brain-mode branch), `HearthWidgets/HearthWidgetBundle.swift` `CpProvider`
  (reads the cache; reload timing from the phone view's deadline), `Shared/CpLiveActivityController.swift` (reads the
  cached phone view), `Hearth/CpBackgroundRefresh.swift` (no ChargePoint scheduling in brain mode),
  `Shared/CpCheckNowIntent.swift` (refreshes from the brain)
- Create: `HearthKit/Sources/HearthKit/CpBrainView.swift` (decode `phone` v1, validate, newer-wins cache)
- Test: `HearthKit/Tests/HearthKitTests/CpBrainViewTests.swift` with fixtures copied from Phase 2 Task 6b's goldens

- [ ] TDD:
  - each fixture phase renders the same `CpSnapshot` as today's path does for the same ChargePoint replies;
  - `unreachableBrainNeverFallsBackToPhone`;
  - `olderBrainSnapshotNeverOverwritesNewer`;
  - version ≠ 1 gives the update copy.
- [ ] Commit `feat: Hearth reads ChargePoint from Hearth Brain`.

### Task 4: Commands through the brain

**Files:**
- Modify: `Shared/CpWidgetOperation.swift` (the brain branch), `Hearth/SettingsRuntime.swift:173` (Auto toggle),
  `Shared/CpLiveSnapshot.swift:84` (Morning commute)
- Create: `HearthKit/Sources/HearthKit/CpBrainCommand.swift` (mapping, requestId, the ack poll, feedback)
- Test: `HearthKit/Tests/HearthKitTests/CpBrainCommandTests.swift`

- [ ] TDD:
  - every mapping;
  - the ack outcomes: finished, failed, dropped, timeout at 15 s;
  - the error copy;
  - `liveActivityAcceptRoutesToBrain`;
  - Morning commute sends `autoOn` to the brain and never `setAuto` locally.
- [ ] Commit `feat: Hearth sends ChargePoint commands to Hearth Brain`.

### Task 5: Settings and copy

**Files:**
- Modify: `Hearth/Settings/ChargePointPage.swift` (Sign-in row → "Runs on: Home Assistant (Hearth Brain)", with health
  and last sync, and a link to the Hearth Brain page `<HA>/dashboard/brain`), the `ConnectionsSection` status row
- Test: render or snapshot via the existing harness (`HearthCaseRenderTests`), plus a unit test of the row model

- [ ] TDD the row model. Render light and dark at 375 and 430 points with the real harness, and compare with the
  approved Settings look (no truncation).
- [ ] Commit `feat: Settings shows Hearth Brain runs ChargePoint`.

### Task 6: Release (TestFlight)

- [ ] Full suites, the Release build, a PR, and Codex clean.
- [ ] Merge, `gh workflow run ios-release.yml`, assign the build to the Internal group
  (`hearth-task-artifacts/tools/asc_wait_assign_template.py`).
- [ ] **Owner live test, with brain 0.2.0 deployed:**
  1. Open Hearth and confirm the ChargePoint card shows the brain's state, with no sign-in prompt.
  2. Settings shows "Runs on: Home Assistant (Hearth Brain)".
  3. Join from the card, then Leave from the widget. Each is confirmed within 15 s and appears in the dashboard
     request log as `iphone`.
  4. Stop the add-on for 1 min. The card says the brain isn't answering, and the phone does not sign in to
     ChargePoint (the add-on log shows no phone traffic).
