# Tap-matrix release gate: plan (Hearth iOS)

Status: **Phase 1, awaiting approval** (2026-12-20). Owner HARD RULE, after QA-89 (TF 101: every tap on
the ChargePoint medium widget, ↻ included, opened the app). The rule: "test each and every button, each
and every click … and evaluate if this is the right UX … the intent of the user." No TestFlight build
ships without a passing tap-matrix record for its exact commit.

- **The product artifact:** `intent-table.md` (this folder). Every surface × stage × tap target, with the
  outcome the user means. Phase 2 builds only after the owner approves it and answers its §Q questions.
- **Code base read:** origin/main @ `a4756484`. Harness branch `test/tap-matrix`, worktree
  `/Volumes/xHome/Github/hearth-ios-wt-tapmatrix`, created from `hearth-ios-wt-deploy`.
- **Fix lane:** `fix/widget-taps-open-app` (`/Volumes/xHome/Github/hearth-ios-wt-widget-taps`) is read
  only from here, never touched (§8).

## 1. What the gate proves

For every row of the intent table, on a Simulator, with real WidgetKit, ActivityKit and SpringBoard:

1. **Foreground state.** Does Hearth, Safari, the App Store or nothing come forward within 4 s?
2. **The redraw.** Does the widget or card show the expected next state (a step's question, a working
   key, the result)? For a no-op: is it unchanged, with the clocks masked?
3. **The command.** Did the stub brain or stub Home Assistant receive exactly the expected command
   (name, arguments, origin)? For a no-op or a step: zero commands.
4. **The landing.** For an allowed app-open: which screen did it land on (a screen accessibility id)?

The outcome vocabulary maps onto these checks:

| Outcome | Foreground | Redraw | Command | Landing |
|---|---|---|---|---|
| acts in place: sends X | none | working, then result | exactly 1 × X | — |
| opens in-widget / in-card step X | none | step X's caption and answers | 0 | — |
| no-op | none | unchanged | 0 | — |
| opens app at S | Hearth | — | 0 (unless the row says so) | screen id S |
| opens ChargePoint / Tesla app | the hand-off URL logged | — | 0 | the URL logged by Hearth |

## 2. Harness design

### 2.1 Targets and code layout (repo `iRedlof/hearth-ios`)

- **A new UI-test target `HearthTapMatrixTests`**, type `bundle.ui-testing`, with its own scheme
  `HearthTapMatrix`. It is separate from `HearthRenderTests`, so the gate runs exactly the matrix and
  nothing else.
- **Shared XCUITest helpers move to `UITestSupport/`** and both targets compile them: `Render.launch`,
  `HomeWidgetPlacement.add/remove`, and the lock and wake selectors from `CpCardLiveShotsTests`.
- **Each test method is one stage group, kept under the Simulator's ~20-launch cap**
  (`RenderSupport.swift`: "the simulator renders black after about 20"). Examples: `testCpWidget_offer`,
  `testCpWidget_steps`, `testLiveActivity_inLine`.
- **Rows are data, not code.** `scripts/tap-matrix/table.py` compiles `docs/tap-matrix/intent-table.md`
  (the approved copy, moved into the repo) into `HearthTapMatrixTests/intent-table.json`. Each row's
  checks come from its ID, its outcome words and a small per-row target spec (accessibility label,
  element kind, or "blank sweep"). The guard (§3) fails if the JSON is stale against the markdown.

### 2.2 Seeding each stage

| Surface | How a stage is seeded | Exists? |
|---|---|---|
| CP medium widget, run card | `-cpCardWidgetStage <stage id>` (`CpCardStageWidgetScreen` → `CpWidgetStageSeam` → the real provider), plus the fix lane's `-cpCardWidgetStageOrigin` for live keys. | Yes (main, plus the fix lane). |
| CP widget, command rows | The same seam with `-cpCardWidgetStageOrigin stub`, so the keys carry an origin the **stub brain** accepts. The extension's intents then really send. | Phase 2 (a small seam addition, after the fix lane merges). |
| CP widget, Beacon states (idle, signed out, setup, notices, errors, placeholder) | New catalog entries `CpCardStageInputs.beaconStates`, drawn through the same seam (`CpWidgetEntryBody` falls back to `CpBeaconView`). | Phase 2. |
| GAP stages (intent table §1c, LA-X-*) | Added to `CpCardStageCatalog`: offer with an unknown deadline, snooze now, sign-in lapsed, canStop false, hold / snooze / prompt elapsed, Stop and Rejoin steps open, stale-kept card. They also join the render, fit and parity audits for free. | Phase 2. |
| Live Activity and Dynamic Island | `-cpCardStage <id>` (`CpCardStageLiveScreen` starts the activity with the stage's `CpLiveContent`). | Yes. |
| Other widgets | The stub Home Assistant (§2.4) serves each state's entities. Loading, error and placeholder states use `ParityCatalog.activateWidget` fixtures. | The stub: Phase 2. Fixtures: yes. |
| App screens | The existing DEBUG sheet flags (`-widgetPage`, `-cpPage*`, `-goodnight`, …), plus navigation from Home against the stub. | Yes. |

Widgets get onto the Home Screen with `HomeWidgetPlacement.add(galleryTitle:)`, one of each kind and
family, placed once per run. Seeds lapse by themselves after 30 min (`CpWidgetStageSeam.lifetime`) and
are cleared at the end.

### 2.3 Tap targeting

- **Keys and ↻:** `springboard.buttons` by accessibility label (the labels the views set, e.g. "Check
  again"). A key the row names but that isn't found fails the row. The harness never falls back to
  coordinates.
- **Text targets:** `springboard.staticTexts` by label: site, stamp, rail word, body lines, caption.
- **Blank sweep:** a 6 × 4 grid over the widget's or card's frame, minus every button frame inflated by
  6 pt. Each surviving point is a case. This is what catches "taps between the keys open the app".
- **Working and off keys:** tapped by label like any key, expecting a no-op.
- **The confirm guard:** answers are tapped ≥ 1.5 s after the step opens. Each `*-EARLY` row taps at
  0.3 s and expects "Tap again".

### 2.4 Commands: a loopback stub, never production, and not the sandbox's real line

The sandbox TEST account joins a **real public ChargePoint line** (hearth-release-surface-checklist.md,
live-join HARD RULE). Hundreds of Join / Accept / Leave taps therefore must not go to the sandbox.

- **Stub server.** `scripts/tap-matrix/stub_server.py` (`python3 -I`, standard library only) serves
  HTTPS on **127.0.0.1** only. It is built from the existing loopback fakes
  (`scripts/brain-e2e/test/fake_ha.py` and `hearth-task-artifacts/cp-confirm-speed-tools/fake_brain.py`):
  - HA REST, the services and template routes;
  - the brain phone routes at `/api/hearth_brain/sandbox/phone/…`;
  - `GET /_stub/log`, every request with its body and time;
  - `POST /_stub/state`, which sets a stage: a phone view built from the same catalog stage
    (exported by a DEBUG `-tapMatrixExportStages` so the JSON equals what the app's own mappings expect).
- **TLS.** The app's `carReady` requires `https://` (`HaConfig.swift:83`). A throwaway CA is minted per
  run and added only to the run's own Simulator (`xcrun simctl keychain <udid> add-root-cert`). It is
  deleted with the Simulator.
- **Pointing the app at it.** The brain is the HA base URL plus `/api/hearth_brain/<instance>/…`, and the
  Simulator is always `sandbox` (`HaBrain.swift:110-125`). A DEBUG-only flag `-tapMatrixStub
  https://localhost:<port>` seeds the HA config (App Group, so the extension uses it too). It **refuses
  any host that isn't localhost or 127.0.0.1**, so production and the real sandbox are unreachable by
  construction. The record notes "stub" as the command source.
- **The sandbox brain** is used for one read-only smoke only: ↻ against the sandbox TEST account while
  idle. It never sends Join, Accept or Leave. It is optional and doesn't gate.

### 2.5 Observing the outcome

- **Foreground:** `hearth.wait(for: .runningForeground, timeout: 4)`, plus the same check for Safari
  (`com.apple.mobilesafari`) and the App Store. SpringBoard must still be frontmost for "none".
- **Opened URLs:** a DEBUG `TapMatrixOpenLog`. When `-tapMatrixStub` is on, Hearth's `onOpenURL` and
  `openFirst` post `{url, handedTo}` to the stub's `/_stub/event`. That lets "opens ChargePoint app"
  pass on a Simulator where ChargePoint isn't installed: the hand-off URL is proven, and the App Store
  fallback is the expected next hop.
- **Landing:** the app's screens and sheets get stable `accessibilityIdentifier("screen.<name>")`, a
  small app change: CpDetailsSheet, ChargePointPage, HomeAssistantPage, SignInView, WidgetPage,
  AllLightsScreen, ThermostatControlsScreen, CarReadingsScreen and the every-day sheets.
- **Redraw:** the widget's accessibility labels are snapshotted before and after the tap, with clock
  and countdown labels masked. A screenshot of the widget's frame goes into the evidence folder either way.
- **Commands:** the stub log delta between tap and settle (10 s for a send, 3 s for the rest).

### 2.5a Judging a Home Screen widget's step on the headless Simulator (2026-12-21)

The experiments of 2026-12-21 (evidence in hearth-task-artifacts/tap-matrix/accept-step-probe-2026-12-21/
and runs/4324d96d83, d22fe52de3, f60bdb1a03, 06ed59ead1-e4a-headless, 1a6a6544a1, e887dc1c1d) showed:

- On the headless iOS 27 Simulator (this Xcode ships no Simulator.app), a Home Screen widget is drawn
  on the display only at discrete moments: a Home press, a tap on the widget, a page change. Between
  them nothing redraws, timers included: the card's Text(timerInterval:) countdown held one value for
  10–21 s on a brand-new Simulator, with or without accessibility queries, in light and dark, and with
  the timer replaced by static text.
- Meanwhile WidgetKit works: chronod logs "reload: succeeded" ~0.5 s after the tap, WidgetRenderer logs
  "View entry update completed" for the step's entry, and the accessibility tree carries the step's
  "Not yet", caption and answer key ~2 s after the tap. No archival failure and no EXC_RESOURCE.
- So a "the display is live" precondition (a visibly ticking timer) cannot be met here, and is not used.

The verdict for a widget step (and close) is therefore:
1. the card's own elements by a live accessibility read (one snapshot of the card's scope): every step
   word drawn after the tap, its new words absent before it; for a close, each stage key back exactly
   once and no step word left; never a pixel change, never a read cached across a tap;
2. AND seen: the card re-hosted (a Home Screen page away and back) and its body, right of the rail, read
   by OCR: each step key drawn once as a whole key line and the caption's words drawn (a close: each
   stage key once, no step word). Every such record says "visible(re-host OCR)=…".
A no-op needs nothing sent or opened, the card's keys unchanged by live read, and its pixels unchanged
between two fresh pictures: the card is re-hosted before the tap, and the tap itself re-hosts it
(coordinator ruling (A), 2026-12-22; a stale "before" made a tap that did nothing look like a change).
Live reads are query counts by exact label (no whole-card snapshot, no element attribute): on this Simulator a
snapshot or a MATCHES count of a widget with a step up blocked for >12 s, and an element read that misses
ends the method. An early second tap is placed blind at the base's second key slot (the tree shows a step
~2 s late, its guard is 1 s) and passes only on "Tap again" plus the Accept step's own keys (coordinator,
2026-12-22). A key drawn on two lines (the Snooze step's four keys) is read as one label and noted in the
case's detail ("keys drawn on two lines"); accepted as shipped design, polish filed as QA-163.

### 2.6 Surfaces XCUITest may not reach, and the documented substitutes

Each is probed on day 1 of Phase 2 (§7 step 0). A substitute is used only if the probe fails, and the
record marks those rows `substitute`, never `passed`.

| Surface | Plan | Substitute if unreachable |
|---|---|---|
| Lock Screen Live Activity | Lock with `pressLockButton` (as `CpCardLiveShotsTests` does), wake, tap the card's buttons in SpringBoard's tree. The Simulator has no passcode, so an app-open goes straight to the app. | HearthKit unit tests assert every `CpCardKeyAction` per stage. The coverage guard proves no `widgetURL` or label-only key sits on the card. Same-stage Home-Screen widget taps cover the shared `CpCardView`. |
| Dynamic Island expanded | Long-press the island (existing helper), then tap its keys. Needs a Dynamic-Island device type (iPhone 17 Pro). | as above |
| Dynamic Island compact / minimal | Tap and expect "opens app at CP details" (Q2's proposed exception) | none needed |
| Lock Screen accessories (Thermostat; ChargePoint later) | Automate Lock Screen customization (long-press → Customize → Lock Screen → add) | A static guard (an accessory view has no Button; its `widgetURL` matches its row) plus a render test. Marked substitute. |
| HA web sign-in (`ASWebAuthenticationSession`), CpSignInView (refused on the Simulator) | not automatable | Unit tests for the routes. The row passes on "lands on the sign-in screen". |
| A phone-locked Disarm, Unlock or Garage Open (device auth) | the unlocked case only | `authenticationPolicy` asserted by a unit test |
| ChargePoint and Tesla apps | not installed | the hand-off URL logged (§2.5) |

### 2.7 A Release-config smoke

The DEBUG seams don't exist in Release, and TF ships Release. So a smaller **Release-configuration
Simulator build** runs the CP widget and Live Activity "no-op" and "↻" rows against the stub. It seeds
the stages through `POST /_stub/state` instead of the DEBUG seam. The Release instance is
`production`, but the host is the loopback stub, so nothing real is reachable. This catches a
Release-only regression like QA-89's.

## 3. The coverage guard (fails closed)

`scripts/tap-matrix/coverage.py` (`python3 -I`, no dependencies) runs in under 5 s. It runs in the PR
workflow `iOS checks` (#281) and again as the first step of every gate run.

1. **Source scan** of `Shared/` (including `Shared/CpCard/`, `CpBeaconView.swift`,
   `CpConfirmStepView.swift`, `CpLive*.swift` and `Panels/`) and `HearthWidgets/`. It looks for
   `Button(intent:`, `Link(`, `.widgetURL(`, `.onTapGesture`, `Toggle(` and the generic key builders
   (`CompactThermostatParts.swift` `CtKey`, `BeaconTilePanelView`, `CpCardKeyButton`). Each occurrence
   becomes an **anchor**: file + enclosing type/function + mechanism + intent or URL symbol. Line
   numbers are not used, since they drift.
2. **`docs/tap-matrix/anchors.json`** maps every anchor to ≥ 1 row ID.
   - An occurrence with no anchor entry → **fail** ("new tappable element without an intent row").
   - An anchor whose code is gone → fail.
   - A row ID that doesn't exist in the table → fail.
3. **Label-only key faces.** A `BeaconPanelKey`, `CpConfirmStepKey` or `CpLiveIslandKey` drawn outside
   a Button needs a row whose outcome is no-op. This is how CPW-ALL-WORKING and LA-ALL-WORKING are
   caught statically.
4. **Stages.** Every `id:` in `CpCardStageInputs.all` / `extraStages` (and later `beaconStates`) must
   be covered by an `ALL` row and its key rows. A new stage with no rows → fail.
5. **Kinds and families.** Every `StaticConfiguration(kind:)` × `supportedFamilies` (and accessory
   families) must have a blank-area row. A new family, e.g. ChargePoint small, with no rows → fail.
6. **F-103, fail-closed.** Any `.widgetURL(` or `Link(` reachable from a ChargePoint widget or Live
   Activity view must map to a row whose outcome is "opens app at …" with an Open app, sign-in or
   setup key, or to Q2's approved island exception. Anything else → fail.
7. **Table freshness.** The `intent-table.json` hash must equal the compiled markdown.

## 4. Running it, under the Mac rules

`scripts/tap-matrix/run.sh --sha <40-hex>` does everything below. A `trap` cleans up on any exit.

1. Checks the worktree is clean and at that SHA.
2. **Build (one heavy job):** `lockf -k /tmp/hearth-locks/xcodebuild.lock taskpolicy -b xcodebuild
   build-for-testing -scheme HearthTapMatrix -derivedDataPath /Volumes/xHome/DevCache/tapmatrix-dd/<sha> -skipMacroValidation`
   (Debug simulator). Then, under the same lock, the Release-config smoke build.
3. **Simulator:** under `lockf -k /tmp/hearth-locks/sim-03.lock`:
   1. create a private device (`xcrun simctl create tapmatrix-<sha> "iPhone 17 Pro"`), boot it, add the
      run's CA;
   2. start the stub on 127.0.0.1;
   3. `taskpolicy -b xcodebuild test-without-building -only-testing:HearthTapMatrixTests`;
   4. then the Release smoke.
4. **Cleanup:** shut down and **delete** the Simulator, delete `/Volumes/xHome/DevCache/tapmatrix-dd/<sha>`, stop the stub,
   delete the CA. Evidence (xcresult, screenshots, stub log) is kept under
   `hearth-task-artifacts/tap-matrix/runs/<sha>/`.

**The toolchain stays the same (2026-12-22).** The App Store replaced Xcode during a build. `run.sh` now
reads Xcode's version and build and CoreSimulator's version (`toolchain.py`, from their plists) before the
build, and again after it, before every test method and at the end. A change voids the run: exit 4,
`VOID.txt` with both versions, no record, the results set aside, the DerivedData deleted. A void run is
neither a pass nor a test failure. Before the build, `simctl` must answer within 60 s.

**A scoped run taps only its scope's rows (2026-12-22).** `scope_rows.py` puts every table row in one of two
lists, by the scope's own patterns. A control is skipped by its row id, after it has been read and given its
row, and only when that row is in the out-of-scope list. A control with no row, an unknown row and a row in
both or neither list are never skipped. Each skipped control is written as "outOfScope, not tapped" and
counted in the record (`outOfScopeNotTapped`), never as passed; a skipped in-scope row fails the record. The
widget is still placed, read and checked for unmapped controls. A run without `--scope` taps everything.

**The alarm card starts each case clean.** It keeps an unconfirmed command until the next one (QA-174, a product
bug with its own cases). After a case that sent a panel, door or garage command, the harness clears it with the
app's DEBUG-only `-tapMatrixStubOff` and seeds again. The record lists each reset and what it cleared (`resets`).
Any reset fails a scoped run; in a full run it fails unless its commands are what that case expects.

**No result is lost** (rerun L: a missing-widget failure was cut in the log, dropped, and its method counted
as passed). The harness writes each result whole to its own file, numbered; the log carries only a short line
for each and an end line with the count. `method_results.py` stores the file and fails the method when the two
differ, a line doesn't parse, the end line is missing (a crash or a watchdog stop) or there is no result at all
(only a `testSelf*` may have none); `record.py` counts them again. Any recorded failure, a missing widget
included, fails its XCTest method; the only exceptions are the approved symptoms below, which are still
recorded as failed. The end line also carries the failed, unexpected and app-launch counts, all checked (at most
12 launches). Two exit statuses for one method fail the record.

**A known failure is one exact symptom, not a row (review of d140f8d2).** `known-failing.json` says which rows may
fail; `symptoms.py` says how: what was tapped, which app and screen came forward, what was opened, which keys were
drawn, and that nothing was sent. The harness, `record.py` and `check_record.py` each judge it, from the `facts` of
the result. Any send, harness fault, overlay, crash, untapped control or other screen fails. The rules end with
their approval, and a full run has none. The one send allowed is `checkPlugs` for W-ALL-STAMP: from the app itself
(the stub tells it from the widget's by its sender and `via`), once, after Hearth came forward. CPB-UPDATE's also
needs the source at the tested commit to still map its key to `chargepoint://`, and the record states the limit:
ChargePoint isn't installed in the Simulator, so `chargepoint://` itself isn't observed.

**One rule says what a tap may send and open (review of 7f18434f).** Every verdict, on a widget, the island, the Lock
Screen or in the app, ends in `verdictFault`: the case's set-up, Hearth still there if it came forward (a crash fails),
the log read again, and nothing sent or opened that the case doesn't declare. A step before a case's mark names what it
sends (`SENT`). A log that can't be read is a fault, never "nothing sent". Plug re-checks are excused by count, sender and
time: the app's own, once, after it came forward; a ↻ key's own, once. `symptoms.py` holds the same rule
(`send_problem`), judged on the same examples as the harness. `record.py` applies it to the facts of every pass and
lists every tap that sent or opened something (`sentOrOpened`); `check_record.py` judges that list again from
`cases.json` at the tested commit.

**A send is judged with its target.** Every case that sends names the device (and the step's temperature or the mode), a rule for
several keys names each key's own command, and a tile's on or off comes from its own words. Accept, snooze, rejoin, still, done and stop
must name the charger or session the made-up brain shows at that moment (`charger`, written by the stub). The right service at another
lock, cover, light, thermostat or charger fails, and a case that names no device can't pass. The record and the gate judge
each pass again from its stored facts (`calls`, `chargers`); a pass without them is refused.

**Nothing falls between two cases.** Each case starts at the exact place in the log where the last read ended. Whatever
was sent after a verdict is recorded as a failure of that tap's row ("after its verdict"); each launch the harness made
since may re-check the plugs once. A method's last tap has no next case: the log stays open for it as long as for any tap
before it in that method, from its verdict to the next case of its group, and at least 12 s, as long as a send is waited for.

**A widget is found by its own identity.** The marker finds candidates; all of the group's `identity` must be drawn in
one of them, and only one. Two that match is a fault. Apple's Batteries has our title but no ↻; Quick's "All lights
off" holds the word "lights". `ws:` groups say what tells them apart (`tellApart`), used only when several match.

**Each card answers for its own gated keys.** `cases.json` lists them per group (`gated`, from the rulings, by size
and stage). The stamp is required of each of the eight widgets, and every key of a Lock Screen stage must be tapped in that
stage's group. One that isn't drawn, or has no result in that group, fails. No rule covers "any button": a button no
rule names is UNMAPPED. `frontmost()` names every installed app, so none in front is taken for the Home Screen.

**Disk.** The build is on `/Volumes/xHome/DevCache/tapmatrix-dd/<sha>`; the Simulator has to stay on the Mac's own disk.
`run.sh` doesn't start with under 10 GB free there, or under 30 GB on xHome, or with xHome not mounted.

Other rules:
- Never edit `/Volumes/xHome/Github/hearth-ios`. Worktrees only.
- No live ChargePoint line is ever joined, so the 30 s live-leave rule can't be broken.

Estimated time is ~60–90 min. One seed serves every no-op and text case of a stage; it is re-seeded
only after a state-changing tap. The first run measures the real number.

### 4.1 Split over GitHub's Macs, and this one (`.github/workflows/tap-matrix-sim.yml`)

The same Simulator steps on GitHub-hosted `xcode-27` runners, in parallel shards, and optionally on the shared Mac for
some surfaces, all on **one build**.

**We test what we ship.** The one build comes from the Xcode that builds the release: `release-xcode.json` pins it
(27.0, 27A266a), `ios-release.yml` must use it in every macOS job, and the gate refuses a record whose build came from
another. The tests are *run* by the shared Mac's Xcode (27.3), on both sides. The record names both. One difference stays
and is in every record: tested is a Debug build for the Simulator, shipped is a signed Release build for iPhone.
So `run.sh` alone on the Mac, which builds with the Mac's Xcode, is for trying things. It says so at its start, and
a recorded run is refused there. **No release counts on a Mac run's own record**, whatever built it: `check_record.py`
takes one only with `--pr-proof`, as one PR's own proof, and the release workflow refuses that option. To move the release to another Xcode, change `ios-release.yml` and the pin together.

**A run**
1. Dispatch the workflow at the commit, with `record`, `shards` and `mac` (what the Mac runs: surfaces, `cp-lock,cp-island,cp-compact`, or single methods, `testLiveActivity01`).
   - **plan** picks run.sh's methods (`test_ci.sh` proves they are the same) and gives each to exactly one part. The
     Mac's share also gets the self-tests: it is the same build, so they hold for every part.
   - **build** makes the one build, bound to the commit and hashed.
   - **shard k/N** tests it, in 6 chunks, and uploads everything it has after each. At most 4 run at once.
2. When the shards are done and their results looked at: `mac_parts.sh <run id>` on the Mac, in a worktree at the same
   commit. The plan has cut the Mac's share into parts of about 45 minutes, before the first tap; each is a
   `run.sh --part <run id>:<k>` of its own, which downloads that build, never makes one, and makes its own Simulator. The
   self-tests are in the first part, and no other starts until they passed. A part that was stopped is repeated whole and none
   of its passes count; one that ran to its end is run again only by the closed list below. 45 minutes is how the plan sizes a
   part: nothing stops one at that time. `run-first.json`, if it is there, names methods whose parts come first (what has no
   result yet, so that a surprise shows while there is time); it changes the order only. Then `publish_part.sh <run id>` hands every attempt of every part over, on one branch.
3. Dispatch the workflow again at the same commit, with `join` (the first run) and `mac_part` (the commit
   publish_part.sh printed). It joins the parts, writes the record and signs it.
4. `fetch_ci_record.sh <the joining run>`, and the usual record-only PR.
Without `mac`, step 1 writes the record itself and steps 2 and 3 fall away.

**What counts.** `ci_assemble.py` lists the join's rules; any of them broken fails the record. In short: one commit, one
build, one Xcode that runs it, one iOS build (27.0, named in `sim_session.sh`), one device; every part there, finished once.
No rule there judges a tap: that stays the harness's and `record.py`'s, over all the parts together.

**When something is dropped.** A shard's job says whether the shard *ran*. A red tap doesn't fail the job, it fails the
record. So "Re-run failed jobs" repeats only what GitHub dropped or somebody stopped, and the finished shards are kept.
A failure in a stopped attempt stays, whatever the next attempt finds: a failed tap (also in the method that was cut
short), a method that exited with an error, a watchdog stop, a missing or broken file. Only a clean stop can be run
again, and both attempts are kept. A finished part run again fails the record,
except by the rule below. Which attempts ran comes from GitHub's own
list of jobs, not from what was uploaded: a chunk that ended without its upload fails the record. The one thing that
can't be known: what a machine that died found since its last upload.

**Repeating a finished part of the Mac's** (`repeats.py`; never a hosted shard). Only when everything that failed in it is one
of these, where the harness never got to judge the case: one of its two texts for a tap window that was missed, or a test home
that refused its stage. The code decides, from the stored results. A card that isn't on the Home Screen, a key that isn't
there, a card that doesn't come back to its base, an alert, a late command, a crash, a self-test, or anything new is a failure, and one failure
stops the repeat. So does a missed window whose taps before it didn't send exactly what the case declares for them: more, less,
or nothing (an unread log looks like nothing). The part is repeated whole, at
most twice, and the reasons are written before its first tap (`repeat.json`). The joining run works them out again. The
record keeps every attempt, and the gate's summary names each repeat and its reasons.

**A machine that isn't usable.** Some of GitHub's Macs never settle once a Simulator is booted (actions/runner-images#15553).
`machine_check.sh` is each shard's first step: one Simulator, the load looked at up to 25 times, a minute or more apart. If the load isn't
at 40 or under twice in a row (a first value, to be set from the samples it keeps), the shard ends as NOT RUN: no chunk
starts, so there is nothing to judge, and "Re-run failed jobs" gives it another machine. Each method starts the Simulator again
and sets the load off again, so `settle.sh` waits by the same limit before each method's tests start, outside the method's
60 min, and `ci_plan.py` warns of a shard that wouldn't fit in its job with every wait at its longest. A machine that doesn't get
calm ends the shard there: that method is NOT RUN, with no result. Each look is kept (`settle.jsonl`), and then the load as the tests start and
every 30 s while they run, to set beside each result's time. This Mac doesn't wait.

**A new run never clears an old one.** `ci_runs.py` lists every other run of the workflow at the commit, from GitHub, and
the record names each with its result; the gate asks GitHub again. A run that was cancelled, had no machine, or whose
taps the harness couldn't judge is only listed, those taps by name. One with a failed tap or self-test, whose findings are lost, or that is
still going, stops the release. For the first two a written reason can answer, in `releases/ios/<sha>.reasons.json`
beside the signed record, in the same PR:
`{"<run id>": {"attempt": 1, "failed": ["exactly what the gate names"], "reason": "why it isn't the app", "reviewer": "who"}}`.
A record-only commit holds those two files, and the release conditions' proof (§5.2), and nothing else. This Mac's own runs aren't on GitHub: `run.sh` keeps each
in a folder of its own, and a part takes that list along. A record made on GitHub alone says "local runs not listed".
A void run (its Xcode was swapped under it) is never a pass, and what it had found before the swap is a failure like any other.
What this can't see: a run deleted on GitHub before the record was made; the runs of another commit with the same content
(an empty commit starts with no history); this Mac's runs from before it kept that list.

**What the gate trusts.** `check_record.py` re-verifies a record's committed bytes against GitHub (`ci_provenance.py`): its
attestation, from this workflow at that commit, for the run and attempt that signed it; that run; and the run whose shards
it holds, with exactly the record's shard jobs (by id), each successful, each and the build on GitHub's own machines. The
Mac's part is the Mac's own word, tied to the one build by its hashes and taken only from the head of the branch made for
that run (`tap-matrix-part/<run>`, kept until the release). Such a record is called what it is, a Mac run on GitHub's
build: it and the gate's summary start with how many of its cases ran where (`ranOn`, counted from the results), and `--require-attested` refuses it.

**Times** (measured: trial run 50860636663, 2026-12-21, and this Mac's kept runs). A method costs about 6 min of restart and
start-up hosted, about 1 min on the Mac, besides its taps. A full run is about 9 h of taps and waits.

## 5. The pass record, and gating `ios-release.yml`

### 5.1 The record: `releases/ios/<sha>.json`

It is written only by `run.sh`, and **never overwritten** (atomic `ln`, like the brain's
`scripts/brain-e2e/lib/record.sh`).

```json
{"sha":"<40-hex>","result":"passed","runner":"scripts/tap-matrix/run.sh","harness":"1",
 "startedAt":"…Z","endedAt":"…Z","xcode":"27A266a","runtime":"iOS 26.x","device":"iPhone 17 Pro",
 "configs":["Debug-simulator","Release-simulator-smoke"],"commandSource":"loopback stub",
 "table":{"path":"docs/tap-matrix/intent-table.md","sha256":"…","rows":246},
 "coverage":{"anchors":N,"unmapped":0,"stagesCovered":32},
 "cases":{"total":N,"passed":N,"substitute":N,"failed":0},
 "rows":[{"id":"CPW-ALL-BLANK","result":"passed","cases":384},
         {"id":"W-THERMO-LOCKRECT","result":"substitute","why":"§2.6 accessories"}],
 "evidence":"hearth-task-artifacts/tap-matrix/runs/<sha>/","stubLogSha256":"…"}
```

`result` is `passed` only when:
- every row is passed (or substitute, where §2.6 allows it);
- there are 0 failed cases;
- coverage has 0 unmapped anchors;
- **no row is still `ASK`**, which is why the owner's answers come first.

### 5.2 Delivery and the gate

This mirrors the brain's `ha/releases/<version>.json` and `promotion-gate.yml` pattern.

- **Delivery.** The record for commit X lands through a record-only PR, so main becomes X → Y, where Y
  adds only `releases/ios/X.json`, `releases/ios/X.reasons.json` where an earlier run needs a reason (§4.1), and
  `releases/ios/X.conditions.json` where X has `docs/tap-matrix/release-conditions.json`: cases the record doesn't hold, each
  proven once on the record's own build. The proof carries the stand-in home's raw log; the gate counts and times
  the commands in it itself (`conditions.py`) and refuses without them. It is made on our own Mac, GitHub attests nothing of it,
  and the summary says so.
- **The gate.** A new first step in the `test` job of `.github/workflows/ios-release.yml`, named
  "Tap-matrix pass record", runs `scripts/tap-matrix/check-record.sh "$GITHUB_SHA"`. It finds the record
  R whose `sha` is either `GITHUB_SHA` itself, or an ancestor X with `git diff --name-only X
  GITHUB_SHA` ⊆ those two files. Then it validates R with jq:
  - `result=passed`, `failed=0`, `unmapped=0`;
  - `table.sha256` equals the table at `GITHUB_SHA`;
  - the row count equals the table's;
  - the harness version is current.
- **On failure** it exits 1. The `release` job (`needs: [test]`) never runs, so there's no archive and
  no `altool` upload. A second copy of the check runs right before "Upload to TestFlight" as a belt.
- **No grandfathering and no override input.** The workflow is `workflow_dispatch` only today. A
  dispatch of an untested ref fails at the first step.
- **`ios-direct-release.yml`** (unsigned archive, no upload) is left alone. It ships nothing to TestFlight.

## 6. Proving the fix lane's fix

The fix lane (`fix/widget-taps-open-app`) is writing `HearthRenderTests/CpWidgetTapsTests.swift` and
the `-cpCardWidgetStageOrigin` seam. That covers offer stages 04 and 07: blank, site, rail, ↻, Snooze,
Accept now and Leave.

- I don't touch that branch.
- After it merges, `test/tap-matrix` rebases onto main and **reuses** that seam. It doesn't fork it.
  Their single test becomes a subset of the matrix.
- Acceptance for their fix is a matrix run on their branch head, reported per row ID. The 47 MISMATCH
  rows include ones their fix may not cover:
  - the working and off keys (CPW-ALL-WORKING / -OFFKEY), which fall through without a full-bleed backstop;
  - the Live Activity's `.openHearth` keys (Rejoin, Stop, Keep charging, I'm done);
  - the Live Activity's and island's blank `widgetURL`;
  - I'm done with no confirm (F-85).

  I'll send them these row IDs so the scope is explicit.

## 7. Phase 2 work order, after approval

These are small PRs, each with its own review and gate. No TF until PR 6 is green.

0. **Platform probes** (a throwaway branch, one Simulator session). Measure:
   - a full-bleed no-op `Button(intent:)` on the Home Screen widget, the Lock Screen Live Activity and
     the expanded island;
   - a compact island tap;
   - an accessory tap with no `widgetURL`;
   - a tap on a `.disabled` `Button(intent:)`;
   - whether a widget `Link` to `chargepoint://` goes straight to ChargePoint or through Hearth.

   The results answer the PLATFORM halves of Q1, Q2 and Q4 with screenshots.
1. **The guard.** `coverage.py`, `anchors.json`, `table.py`, the table moved into `docs/tap-matrix/`,
   and wiring into `iOS checks`. It fails today on the MISMATCH anchors, so it lands with those rows
   marked `known-failing` and an expiry of the TF they're fixed in.
2. **The stub and app seams.** `stub_server.py`, the DEBUG `-tapMatrixStub` flag (loopback only),
   `TapMatrixOpenLog`, screen ids, and the GAP and Beacon stages in the catalog.
3. **`HearthTapMatrixTests`, ChargePoint.** The widget run card and Beacon states, against the stub.
4. **Live Activity and Dynamic Island.** Plus the substitutes where the probes said so.
5. **The other widgets, deep links and app screens.**
6. **`run.sh`, the record writer, `check-record.sh` and the `ios-release.yml` gate.** The first real
   record goes to the fix lane's merge commit.

Every PR ends with "🤖 Generated with [Claude Code](https://claude.com/claude-code)". Commits carry no
Co-Authored-By.

## 8. Coordination

- **Fix lane:** read-only from here; it is proved by this harness (§6).
- **Android parity:** the peer session owns it. The table's row IDs and outcomes are platform-neutral,
  so the brief can reuse them one-to-one. Android-only items: its rail and site → details sheet (Q3),
  and 2×1 / 2×2 families.
- **Owner answers needed before Phase 2 can finish:** the 18 questions in the table's §Q. Phase 2 PRs 0–2
  don't depend on them and can start on approval.

## 9. Risks

- **SpringBoard flakiness, and the ~20-launch cap.** Mitigation: small test methods, a reseed helper,
  and one retry per case that is logged and counted. A case passing only on retry is reported in the
  record.
- **WidgetKit reload throttling on the Simulator.** The seam reloads from the app
  (`WidgetCenter.reloadAllTimelines`). The fix lane's test already works this way.
- **iOS 26 behaviour drift** (e.g. no-op buttons in Live Activities). The day-0 probes are re-run when
  the Xcode or runtime changes. The record pins both.
- **Run length vs. the shared Mac.** Background priority, one heavy job, and the sim lock is held only
  while testing. If it runs longer than 90 min, split it into two lock windows: ChargePoint, then the rest.

## 10. As built (Phase 2, 2026-12-20)

What changed from §2 while building, and why:
- **Stages are seeded through the stub, not the DEBUG widget seam.** The app's `-tapMatrixExport` writes each catalog stage's brain snapshot (`CpCardStageInputs.brainView`, the exact phone view `homeCard` reads). The stub serves it, and the real brain-mode path draws it.
  - So the keys are live, with real brain origins, and every "sends" row proves the command reached the stub.
  - The Live Activity is started by the app itself (a foreground run with a brain view), so its keys are live too.
  - The fix lane's `-cpCardWidgetStageOrigin` seam isn't needed for the matrix.
- **The steps (11–17), failures and "no answer" are reached by real taps** on the stub-driven card. The stub's command modes are `fail` (the request row fails) and `hang` (it never finishes).
- **Discovery.** On every card the engine taps every drawn text, every button no explicit case covers, and up to six blank points. A drawn element no rule maps is a failure (`UNMAPPED-*`): the runtime half of the coverage guard.
- **The guard lints `.invalidatableContent()`.** It was QA-89's root cause, found by the fix lane: on a control's label, the tap went to the widget's URL. Every use is an anchor naming the rows whose taps it can steal.
- **The Release-config smoke (§2.7) isn't built yet.** Release has no seam to reach the stub. The way in is the stub implementing HA's OAuth sign-in (`/auth/authorize` → `hearth://auth-callback`), driven by XCUITest. Records carry `configs: ["Debug-simulator"]` until then.
- **Records:** `releases/ios/<sha>.json`, delivered by a record-only commit. `check_record.py` accepts the record's own commit, or a descendant whose only changes are under `releases/ios/`.
- **`docs/tap-matrix/known-failing.json` starts empty**, so every row must pass. An entry needs its bug and the owner ruling that allows shipping with it.
- **No scope is approved (2026-12-22), so every release needs the full matrix.** The one-time scope for the QA-89/109/110 TestFlight (F-110, approval TF-QA89-109-110) was given up unused. Its approval, digest, pins and the four known-failing rows bound to it are removed. `scope_pins.py --check` pins nothing without an approved scope, and `check_record.py` refuses any scoped record, including one under that approval put back unchanged. A new scope needs its own approval in scopes.json.

### 10.1 Sign-offs: what they are and what they are not

A substitute's `approval` in cases.json (`by`, `date`, `ruling`) records the coordinator session's
written ruling, relayed to the harness in that session's messages. `by` names the session
("glimpse-82"), not a person, and it is not a cryptographic identity: anyone who can edit cases.json
on a branch can write one. What keeps it honest is review, not the gate. CODEOWNERS on
scripts/tap-matrix/, docs/tap-matrix/ and releases/ios/, and record signing (the follow-up PR for
review item I1) are what make an edited sign-off or record visible and refusable. Until that PR
lands, a release's job summary prints every substitute with its sign-off, so a reviewer sees each one.

### 10.1a Version B: a record without a shard of GitHub's (switched off)

`docs/tap-matrix/mac-only.json` would let one release count although all its taps were made on our own Mac (`mac_only.py`). The file
isn't in the repository, and without it the plan, the assembler and the gate refuse as before.

- **It is no proof that the owner said yes.** `"by": "owner"` is a word in a file. The agents here work through the owner's own GitHub
  account, so neither a commit's author nor an approval by that account shows who decided. The switch prevents accidents, no more. It is
  added only after the owner's own message in the main chat, never on an agent's word.
- It names one app commit and one TestFlight build number. The tested commit is that app and this file alone; the one commit
  that writes the file changes nothing else. The build number is the release workflow's run number, so a second dispatch is refused.
- **No renewal.** The file at the release is the one the taps were made under, to the byte: another TestFlight, app, build or end date is
  another permission.
- **A failed release is re-run as the same run, never dispatched again.** GitHub's "Re-run" keeps the commit and the number. The job that uploads
  runs the whole gate itself, right before the upload, so "Re-run failed jobs" can't skip it: the file, its dates and main's latest commit
  are judged anew each time. main therefore stays at the release's commit until the upload has succeeded.
- **The number can be lost.** Every dispatch of `ios-release.yml` takes the next number, a cancelled or failed one too, and then the taps made for
  that number can't be released. From the moment the number is named until the release, nobody starts `ios-release.yml`. Right before the
  Mac's first part starts, `gh run list -R iRedlof/hearth-ios -w ios-release.yml -L 1 --json number,status` has to show the number before the
  file's, completed; otherwise the Mac doesn't start.
- Dates count only as YYYY-MM-DD, for seven days at most, and a committed record without a shard uses the file up.

### 10.2 Review fixes (independent review of 6df865b1, 2026-12-21)

- C1: Lock Screen steps and closes are judged by Vision OCR of the card (every `all` word drawn); a
  close only after its step was proven open (its answer key found drawn); every key, first and later,
  is tapped where OCR finds its word, never at a predicted position. Self-tests: testSelfLockJudge,
  testSelfScreenText (run first in every run).
- C2: the record requires every method's exit status (0, no watchdog), exactly one result per case
  id, and a DISCOVERY result per discovering group; discovery that reads nothing, or not the group's
  own labels, is a fault. Self-tests: test_record.sh (C2 cases).
- I3: a run builds and tests a fresh `git worktree add --detach <sha>`; the tree must stay exactly the
  commit (HEAD, tracked and untracked files) through the build and the run. Self-tests: test_run_tree.sh.
- I6: sends are exact: the expected count of the one command or service, nothing else sent or opened.
- I7: Allow is only ever tapped on an alert naming Hearth and notifications or Live Activities.
- I8: the island counts as expanded only when its own rect draws the site or a stage key; snapshot
  elements are hittable only when their live element says so.
- I9: every EDGE point is tapped (no cap).
- I10: refused, busy and inPlace need positive evidence (the words drawn, or the send); the lint
  refuses them without it.

### 10.3 Near a key (QA-177, 2026-12-22)

- A group's `near` rules (cases.py `NEAR`) tap by geometry (`NearPoints`, self-test testSelfNear):
  `reading` (each reading within 20 pt of a key, or the closest one, at its point closest to the key),
  `sweep` (set distances outside the key) and `edges` (2 pt inside its edges). A rule that finds nothing
  to tap fails. The DISCOVERY line lists every element's frame, so a result gives each key's size.
- The frames are the accessibility frames. A key whose touch area is grown reports the grown frame, so its
  edge taps then prove the grown area, which holds the drawn key.
- Before each tap: the stub's log is quiet for 3 s, and the key is where it was when the point was chosen (else
  NOT TAPPED, a failure). A no-op tap then sends nothing, reads nothing (beside ↻ that is what to catch) and, on a
  build whose card has a catcher, adds exactly one to the catcher's count. An edge tap needs its own key's
  command: service, entity and, for − / +, the temperature one step down or up.
- Every point off a key expects one answer: no key acts, not even the nearest (no tile's area reaches past its drawing,
  so the 6 pt between two tiles is the catcher's). Its result names the nearest key by the measured frames, both at a tie.
- `proofOnly` groups run only when `--only` names them, never in a full run. `near_proof.py plan main|head|repeat`
  prints the list; `near_proof.py verdict` judges the results: any failed tap in any pass fails, no majority; so does a method
  that didn't finish, or a planned tap missing from any pass.
- Passes: safety keys' readings and edges 5, sweeps 3; everything else 3, 3 and 1; 5 wherever main sent a command.
- Before the merge (coordinator, 2026-12-22): `plan gate` on the fix (every card with a lock, garage, alarm or
  thermostat key, and Lights; the readings three times, each key at 2 and 11 pt and inside its top and bottom edge once)
  and `plan gate-main` on main, one point a card. The other cards are tapped by the next full run: every reading
  once and each key at 7 pt and inside its top and bottom edge. The rest of the repeats stays available.
- The whole proof: `plan main` on main, `plan head` and `plan repeat --main <main's results>` on the fix. Main must
  show Lights' time and the square's "68°" sending; if it doesn't, a pass on the fix proves nothing.
- Not covered: Live Activities and the Lock Screen (their cards expose no text frames).
