# Hearth Brain pushes — Phase 3b Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.
> Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** the brain keeps the iPhone's ChargePoint Live Activity current, and sends its alerts, through APNs,
so the Lock Screen is right with Hearth closed. Only the phone that started the run hears about it.

**Architecture**
- **Phone → brain.** The phone registers its tokens with `POST /api/hearth_brain/push` (HA, allowlisted),
  forwarded to the add-on's `POST /v1/push/register`. Commands carry the phone's `deviceId`, so a run knows its
  initiating phone.
- **Brain → APNs.** A `PushCenter` actor owns the tokens (`/data/push-tokens.json`), the APNs key
  (`/data/apns-key.json`), one APNSwift client per environment, a queue, per-token rate limits and the retry
  rules. It never sees the ChargePoint transport.
- **What to push.** `BrainRuntime+Push.swift` decides, from the run and the phone view the brain already builds.
  It uses the iPhone's own rules (`cpLiveContent`, `cpLiveDecide`, `cpOfferAlertRoute`, `cpAlertAllowed`,
  `cpAlertContent`, `cpDoneChargingReached`) from HearthCore. So the pushed content state is the very
  `CpLiveContent` value the phone would draw.

**Tech stack:** Swift 6 on Linux, Hummingbird 2, APNSwift 8.0.0 (swift-server-community; AsyncHTTPClient,
HTTP/2, ES256 JWT through swift-crypto), Swift Testing. The HA integration is Python 3.14, pytest, ruff, and
mypy --strict.

**Spec:** `docs/superpowers/specs/2026-12-07-cp-brain-design.md`
- §5.3: the run carries the initiating device; a Join from another phone takes the run over.
- §5.4: pushes go to the initiating device only; the APNs key is kept 0600 and backup-excluded.
- §5.5: the Live Activity is started and updated by push.

**Depends on:** brain 0.2.3 (main). Lane `feat/brain-ux-fields` (0.2.4) touches `BrainEvent`, the store,
`SnapshotDTO` and the runtime. Expect textual conflicts in those enums and switch statements, and merge them
by hand. This lane ships **0.2.5**.

## Global Constraints

**Secrets**
- **The APNs `.p8`** is never printed, logged, committed or copied into the repo.
  - The owner sets it once through `PUT /api/hearth_brain/push_key` (DOCS.md, "Pushes to your iPhone").
  - The brain keeps it in `/data/apns-key.json` (0600, `backup_exclude`).
  - Its PEM is registered with `SecretRegistry` before anything can log.
- **Push tokens** (alert, push-to-start, per-activity update) live only in `/data/push-tokens.json` (0600,
  `backup_exclude`).
  - Never in `run.json`, `settings.json`, the event store, the snapshot or a log line (the earlier carry rule).
  - Each token is registered with `SecretRegistry` on load and on registration.
  - Logs name a device only as "iPhone (…4f2a)".
- **`run.json`** gains only the initiating phone's `deviceId` (a random install id, not a token).

**Payload**
- **The content state** is HearthCore's `CpLiveContent` (the iPhone's `CpLiveActivityAttributes.ContentState`)
  encoded with a default `JSONEncoder`.
  - Dates are `deferredToDate`, which is what ActivityKit's default `JSONDecoder` reads: seconds since 2001 as a
    JSON number.
  - The content is built by `cpLiveContent(state, origin:, checkedAt:)` from the brain's phone view.
  - The keys' origin is `CpBrainKeyOrigin(scope:, target:).encoded`. That type moves from HearthKit to HearthCore,
    so both sides encode it with one piece of code. `scope` is the HA account scope the phone registers.
  - A golden test pins the bytes.
- **Push-to-start** sends `attributes-type: "CpLiveActivityAttributes"`, `attributes: {"accountName": …}` and
  `input-push-token: 1`.
- **Topics.** Live Activity pushes use `com.rohit.hearth.push-type.liveactivity`; alert pushes use
  `com.rohit.hearth`.

**APNs client**
- **Library.** APNSwift `APNSClient` (battle-tested; HTTP/2 over AsyncHTTPClient). Its `.jwt` method makes the
  ES256 token, and `APNSAuthenticationTokenManager` refreshes it every 55 min, under APNs' 60-min limit.
- **Environment.** Sandbox or production comes from the environment the phone reported with each token
  (`development` / `production` APNSwift environments). There is one client per environment, made lazily.
- **Timeout.** Each send times out after 15 s; APNSwift's own deadline is `.distantFuture`.
- **Retries.** A 4xx is never retried, except 429. A 429, a 5xx or a transport error is retried, at most 3
  attempts in all (1 s, then 5 s).
- **Invalid tokens.** A 410, or a 400 `BadDeviceToken`, drops that token from the store at once.
- **Rate limit.** At most 12 sends per token in any 60 s. A 429 holds the token for 60 s. A Live Activity update
  still queued for a device is replaced by a newer one; an alert is never replaced.
- **Counters.** Each finished push records one `push` event. The store bumps the existing `pushes_sent` or
  `pushes_failed` daily counter, so the snapshot's `calls.pushesSent` / `calls.pushesFailed` are live.

**Safety**
- **No ChargePoint calls.** Pushes never call ChargePoint: `PushCenter` holds no transport, and the decisions use
  only state the runtime already read.
- **Nothing outside a run.** Nothing is sent while no run is active. The one exception is the single `end` push
  (plus its final content) when a run ends.
- **Watch-only.** Watch-only changes nothing here: it stops acting, not telling.
- **Nowhere to send.** With no key, no registered device or no token of the needed kind, nothing is sent and one
  log line says why, when the reason changes.

**Housekeeping**
- TDD: each new behaviour gets a failing test first; RED is shown in the PR.
- Conventional commits. No Co-Authored-By. The PR body ends with the Claude Code line. Wait for CI green.

## Review Focus
1. **A token leaks into a log, an event, the snapshot or run.json.** Test: `tokensNeverReachLogsEventsOrRunFile`.
2. **The wrong phone hears about a run.** Tests: `onlyTheInitiatingPhoneGetsPushes` and
   `aJoinFromAnotherPhoneTakesTheRunOver`.
3. **A push causes a ChargePoint call, or goes out with no run.** Tests: `pushesNeverCallChargePoint` and
   `nothingIsSentWithoutARun`.
4. **A 4xx is retried, or an invalid token is kept.** Tests: `a4xxIsNeverRetriedExcept429`,
   `a410DropsTheToken` and `badDeviceTokenDropsTheToken`.
5. **The content state drifts from the app's.** Test: `contentStateIsTheAppsEncoding`, a golden fixture plus a
   decode with a default `JSONDecoder` into `CpLiveContent`.

---

## Brain tasks (this lane)

### B1: APNSwift and the shared key origin
**Files**
- `brain/Package.swift`: APNSwift 8.0.x with no default traits, and swift-crypto; macOS 15 for local builds.
- `HearthCore/Sources/HearthCore/CpBrainKeyOrigin.swift`: moved from `HearthKit/…/CpBrainCommand.swift`. Its API
  is unchanged; HearthKit re-exports HearthCore.
- `encoded` now uses sorted keys. A fresh `JSONEncoder`'s key order changes from one encode to the next, so equal
  content compared unequal. Readers parse the origin, so the order was never a format.

**Steps**
- [ ] Build `brain` on macOS and Linux CI.
- [ ] HearthCore tests `keyOriginEncodingIsStable` and `keyOriginEncodingIsDeterministic`.
- [ ] HearthKit tests pass unchanged.

### B2: Push token store
**Files**
- `brain/Sources/BrainCore/Push/PushRegistry.swift`: `PushDevice` and `PushRegistration`.
- `brain/Sources/BrainCore/Push/PushTokenStore.swift`: `/data/push-tokens.json`, 0600, versioned.

**Rules**
- At most 4 devices; the newest registration is kept.
- A registration replaces that device's tokens as a whole. One with no tokens at all removes the device.
- A damaged file means no devices, and is logged once.
- Tokens are hex (64–400 characters), stored in lowercase.

**Steps**
- [ ] TDD:
  - `registrationReplacesTheDevicesTokens`;
  - `emptyRegistrationForgetsTheDevice`;
  - `fifthDeviceEvictsTheOldest`;
  - `fileIsOwnerOnly`;
  - `tokensAreRegisteredAsSecrets`;
  - `damagedFileMeansNoDevices`.

### B3: APNs key store
**Files**
- `brain/Sources/BrainCore/Push/ApnsKeyStore.swift`: `{keyId, teamId, pem}` in `/data/apns-key.json`, 0600.

**Rules**
- `keyId` and `teamId` are 10 capital letters or digits.
- The PEM must load as `P256.Signing.PrivateKey`.
- The PEM is a registered secret.

**Steps**
- [ ] TDD:
  - `savesAValidKey`;
  - `refusesANonP256Key`;
  - `refusesABadKeyId`;
  - `forgetRemovesTheFile`;
  - `keyNeverLogged`.

### B4: API
**Routes**
- `POST /v1/push/register` with `{deviceId, environment, scope, alertToken?, pushToStartToken?, activityTokens?}`
  answers 204. A wrong field is 400 and names the rule only.
- `PUT /v1/push/key` with `{keyId, teamId, key}` answers 200 `{"configured":true,"keyId","teamId"}`.
- `DELETE /v1/push/key` answers 204.
- `POST /v1/command` takes an optional `deviceId` (a UUID, iphone source only).
- The snapshot gains `push: {configured, devices}`.

**Steps**
- [ ] TDD in `BrainPushAPITests`:
  - each 400;
  - 204 and stored;
  - the key route round trip;
  - the snapshot block;
  - `commandDeviceIdOnlyFromIphone`.

### B5: Payloads
**Files**
- `brain/Sources/BrainCore/Push/PushPayloads.swift`: builds APNSwift messages for:
  - `liveUpdate(content, alert?, priority, staleDate)`;
  - `liveStart(content, accountName)`;
  - `liveEnd(final?, dismissNow)`;
  - `alert(CpAlertContent, timeSensitive)`.

**Rules**
- The stale date is the content's own (the deadline), else 15 min after the push. The 10-min refresh keeps it
  fresh; it goes stale if the brain stops.
- Expirations: 5 min for Live Activity pushes, 1 h for alerts.
- Alerts carry the thread id `cp` and the collapse id from `CpAlertContent.id`.

**Steps**
- [ ] TDD:
  - `contentStateIsTheAppsEncoding` (golden);
  - `startCarriesAttributesAndInputPushToken`;
  - `endDismissesAtOnceUnlessDone`;
  - `alertUsesAppTopicAndCollapseId`.

### B6: PushCenter (sending)
**Files**
- `brain/Sources/BrainCore/Push/PushCenter.swift`: the queue, the clients per environment, the rate limit,
  retries, pruning, timeouts and counters.
- `brain/Sources/BrainCore/Push/ApnsClients.swift`: the production factory, and the seam the tests stub with an
  `APNSClientProtocol`.
- `BrainEvent.push(kind:ok:note:)`: the store bumps `pushes_sent` or `pushes_failed`.

**Steps**
- [ ] TDD with a stub APNs client (no network):
  - `sandboxTokenGoesToSandbox`;
  - `a4xxIsNeverRetriedExcept429`;
  - `a5xxIsRetriedThreeTimesAtMost`;
  - `a410DropsTheToken`;
  - `badDeviceTokenDropsTheToken`;
  - `perTokenRateLimit`;
  - `aQueuedUpdateIsReplacedByANewerOne`;
  - `countersReachTheSnapshot`;
  - `noKeyMeansNothingSent`;
  - `productionClientBuildsFromAKey` (made, never sent).

### B7: What the brain pushes, and when
**Files**
- `brain/Sources/BrainCore/Runtime/BrainRuntime+Push.swift`
- Hooks in `advanceRun`, `runCommand`, `finishRun`, `autoAlert`, `tellOwnersTurn` and Auto's `act`.
- `RunRecord.deviceId`.

**The device**
- A run is tied to the initiating phone: the `deviceId` of the Join (or of the `autoOn` that started the run).
- A run started from the dashboard or by Auto goes to the most recently registered phone.

**Updates**
- After every reading and every command, `cpLiveDecide` against the content last pushed for the run:
  - `start` or `update` is sent to the device's activity tokens;
  - with no activity token, a run from a non-phone source sends **push-to-start** once;
  - an update that changes only `checkedAt` is sent only when the last push is 10 min old (priority 5);
  - a phase change, or an offer alert riding on it, is priority 10.

**Ending**
- When the run ends: one `end` push. The final content is kept when the last content is Complete (`done`);
  otherwise it is dismissed at once.

**Alerts**
- Offer, second offer, accepted and snoozed (Auto's own steps), drive now, failed, done, and move
  (`doneCharging`), each with `cpAlertAllowed(settings.alerts)`.
- `cpOfferAlertRoute` puts an offer on the Live Activity when the phone has an activity token, else it is an
  alert push. An update that could not carry it falls back to the alert push (`cpOfferAlertFallsBack`).

**Takeover**
- A Join from another phone moves the run to that phone. The old phone's activity gets an immediate `end`.
- A Join from the phone a dashboard run was already pushing to only ties the run to it by id. That phone is not
  told the run moved.

**Sign-in gaps**
- While the session is not live (ChargePoint ended it, and the brain is signing in again), no Live Activity push
  is made. A momentary "signed out" never ends the activity.

**Dead tokens**
- After an `end` is delivered, that activity's token is forgotten, so a later run is pushed to start, not
  "updated".

**Steps**
- [ ] TDD in `BrainRunPushTests`:
  - `phoneRunUpdatesItsActivityOnEveryChange`;
  - `dashboardRunPushesToStartOnce`;
  - `checkedAtAloneWaitsTenMinutes`;
  - `runEndSendsOneEnd`;
  - `offerRidesOnTheActivity`;
  - `offerWithoutActivityIsAnAlert`;
  - `alertPrefsAreHonoured`;
  - `acceptedAfterAutoAccepts`;
  - `doneChargingIsMove`;
  - `onlyTheInitiatingPhoneGetsPushes`;
  - `aJoinFromAnotherPhoneTakesTheRunOver`;
  - `nothingIsSentWithoutARun`;
  - `pushesNeverCallChargePoint`;
  - `tokensNeverReachLogsEventsOrRunFile`.

### B8: Server wiring
**Steps**
- [ ] `BrainServer` runs `PushCenter.run()` as a service, and shuts the APNs clients down after the group.
- [ ] `main.swift` loads the token and key files before the loop.
- [ ] The existing server test still passes.

### B9: HA integration
**Files**
- `views.py`: `PushView`, `POST /api/hearth_brain/push` → `/v1/push/register`.
- `views.py`: `PushKeyView`, `PUT`/`DELETE /api/hearth_brain/push_key` → `/v1/push/key`.
- `const.py`
- `manifest.json`: 0.2.5.

**Rules**
- Both views are allowlisted, as the other views are. Bodies are never logged.

**Steps**
- [ ] pytest:
  - the new routes in `ROUTES`;
  - forward and relay;
  - 403 when not allowlisted;
  - 413 for a large body.
- [ ] Coverage stays ≥ 95 %, and ruff and mypy pass.

### B10: Add-on 0.2.5
**Steps**
- [ ] `config.yaml`:
  - version 0.2.5;
  - `backup_exclude` gains `push-tokens.json*` and `apns-key.json*`;
  - the description stays.
- [ ] `BrainVersion.current = "0.2.5"`.
- [ ] DOCS.md:
  - the "Pushes to your iPhone" one-time setup;
  - the backups list;
  - privacy ("Apple's push service").

---

## iPhone tasks (next lane)

### I1: Capabilities
**Entitlements**
- `aps-environment` (development for Debug, production for TestFlight/Release) and Time Sensitive Notifications.

**Info.plist**
- `NSSupportsLiveActivities` is already on.
- `NSSupportsLiveActivitiesFrequentUpdates` is optional, for deadline updates.

**Steps**
- [ ] Verify with the Release simulator build and a TestFlight build (TestFlight is production APNs).

### I2: Install id
**Files**
- `Shared/CpPushIdentity.swift`

**Rules**
- A random lowercase UUID is kept in the App Group and survives updates. It is never derived from hardware.
- Every brain command body carries it as `deviceId`: `HaClient.brainCommand(…, deviceId:)`.

**Steps**
- [ ] Test: `commandBodyCarriesDeviceId`.

### I3: Tokens
**What to collect**
- The alert token, from `UIApplication.registerForRemoteNotifications()` in brain mode.
- The push-to-start token, from `Activity<CpLiveActivityAttributes>.pushToStartTokenUpdates` (iOS 17.2+).
- Per-activity update tokens:
  - start activities with `pushType: .token` in brain mode;
  - observe each `activity.pushTokenUpdates`;
  - observe `Activity.activityUpdates`, to catch activities the brain started by push.

**Format**
- Tokens are hex, lowercase.
- The environment comes from the build: Debug is `sandbox`; TestFlight and App Store are `production`.

**Steps**
- [ ] Test the pure parts in HearthKit:
  - `CpPushRegistration` encoding;
  - "changed → send";
  - hex formatting.

### I4: Registration
**Calls**
- `HaClient.brainRegisterPush(_:)` → `POST /api/hearth_brain/push` with
  `{deviceId, environment, scope: HaConfigStore.requestScope(), alertToken, pushToStartToken, activityTokens}`.

**When to send**
- On any token change, on entering brain mode, and on foreground. Debounce for 2 s, and send only when the body
  changed since the last 204.
- On leaving brain mode, send the empty registration (the brain forgets the device).

**Steps**
- [ ] Tests:
  - `registrationSentOnTokenChange`;
  - `noResendWhenUnchanged`;
  - `leavingBrainModeForgetsDevice`;
  - `403ShowsHaUserCopy`.

### I5: Live Activity in brain mode
**Rules**
- The local controller still updates the activity in the foreground (same content, newer `checkedAt` wins).
- An activity the brain started by push is adopted: it is `showing`, and never doubled by a local start.
- The attributes type name `CpLiveActivityAttributes` and its `accountName` field are now a wire contract with the
  brain. Add a comment, and a test that decodes the brain's golden start payload.

**Steps**
- [ ] Tests:
  - `brainGoldenContentStateDecodes`, decoding `brain/Tests/BrainCoreTests/Fixtures/push-content-state.json`
    into `CpLiveContent`;
  - `pushStartedActivityIsNotDoubled`.

### I6: Alert pushes
**Rules**
- `UNUserNotificationCenter` shows brain alerts (thread `cp`; collapse ids `cp.offer`, …).
- In brain mode the phone posts no local copy of an alert the brain sends (avoid a double alert). The phone's
  own Auto already stands down.
- A tap opens the ChargePoint page.

**Steps**
- [ ] Test: `brainModePostsNoLocalOfferAlert`.

### I7: Settings row
**Rules**
- The "Hearth Brain" row shows "Pushes: on" or "Pushes: off", with the reason ("Allow notifications", "Live
  Activities off").

**Steps**
- [ ] Ship a TestFlight build: `gh workflow run ios-release.yml -R iRedlof/hearth-ios`.

## Owner setup (once, after 0.2.5 is installed)
1. **Restart.** Update the add-on to 0.2.5 and restart it.
2. **Send the key from the Mac.** The key never appears on screen. `HA_URL` is the Home Assistant address;
   `HA_TOKEN` is a long-lived token of the allowlisted user, typed at `read -s`, so it is neither shown nor in
   the shell history.
   ```sh
   printf 'Home Assistant token: '; read -rs HA_TOKEN; echo
   jq -n --rawfile key /path/to/AuthKey_F7PS4HT2U3.p8 \
     '{keyId:"F7PS4HT2U3", teamId:"5D7M37QQLU", key:$key}' |
   curl -sS -X PUT "$HA_URL/api/hearth_brain/push_key" \
     -H "Authorization: Bearer $HA_TOKEN" -H "Content-Type: application/json" --data-binary @- \
     -o /dev/null -w '%{http_code}\n'
   ```
   It prints `200`.
3. **Check the add-on.** The Log tab says `APNs key F7PS4HT2U3 saved`. The snapshot's `push.configured` is
   `true`.
4. **Register the phone.** After the iPhone lane ships, open Hearth once in brain mode; `push.devices` becomes 1.
