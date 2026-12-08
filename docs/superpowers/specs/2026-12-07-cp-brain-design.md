# Hearth Brain: ChargePoint waitlist runner on Home Assistant (design)

Status: draft for owner approval · 2026-12-07 · scope: iOS only

## 1. Why

On iPhone, Hearth can't watch the ChargePoint waitlist reliably. Apple gives apps no exact background wake-ups and no
periodic polling. The widget extension can't update the Live Activity (seen on build 64: "no activity (seen 0)"). So
offers get missed and the Live Activity lags behind the real state. ChargePoint's own phone sign-in also lapses about
every 2 hours, which means signing in again by hand.

The owner wants an always-on **brain** at home that:
- runs the waitlist (join, Auto accept/snooze, alerts) on a real clock,
- stays signed in by itself,
- keeps the iPhone, which stays a full remote, up to date within seconds.

## 2. Goals, non-goals, anti-goals

**Goals (owner's words in quotes)**

1. **Stays signed in by itself.** The brain stores the ChargePoint password ("I'm okay to store the password").
   - It detects when the session has expired and signs in again at once.
   - Retries are staggered (2–3 tries). If sign-in keeps failing, it "immediately" tells the phone, so the owner can
     use the ChargePoint app and isn't blocked.
2. **Started from the phone.** A Join from the iPhone starts a run.
   - The brain reports **only to the phone that started it**.
3. **The phone stays in control.** "Cancel in between, snooze in between, basically anything I can do on my phone
   right now": the phone sends the command and the brain carries it out.
4. **Live Activity and alerts are pushed** by the brain, so they match the real state within seconds.
5. **A full dashboard page in Home Assistant**, "actionable, trackable":
   - action buttons;
   - every request logged, with what the brain did for it;
   - failures along the way, and whether each request "made it till the end";
   - dropped requests;
   - the number of logouts (session expiries) and the number of logins.
   - Purpose: "so that we continue tracking and understanding and improving it."
6. **Measure, don't assume, how long a session lasts.**
   - ChargePoint sets a 180-day `auth-session` cookie. The owner doesn't trust it ("If it works beyond two hours,
     then only we will be able to prove that it works").
   - The brain tries to keep using a session, re-signs in the moment it fails, and records each session's real
     lifetime on the dashboard.

**Non-goals (for now)**
- Android. The Android app keeps its on-device engine.
- More than one ChargePoint account, or more than one run at a time.
- Notifying every phone in the house.
- Commute auto-join, geofences, and starting a run without a phone tap.

**Anti-goals (a failure even if it "works")**
- Locking the owner's ChargePoint account through repeated bad-password tries.
- The phone and the brain both acting on the same offer (a double accept, or a snooze racing an accept).
- Silent failure: a run that stops, or a sign-in that's broken, without the phone hearing about it.
- The password, session, email or push tokens appearing in any log, the dashboard, a backup or git.
- Hand-rolled plumbing where a battle-tested library exists.

## 3. What we already know (evidence)

**Password sign-in works from home (spike, 2026-12-07, one try, read-only)**
- `POST https://account.chargepoint.com/account/v2/driver/profile/account/login` with an iOS-style `deviceData` +
  `username` + `password` → **200**.
- The reply has keys `sessionId`, `ssoSessionId`, `user`, etc.
- Cookies set: `auth-session` (Max-Age 180 days) and `datadome` (1 year).
- A profile read with the new session → 200.
- A DataDome bot check is present (`X-DataDome` header) but let a home IP through. This is why the brain lives at home,
  not in the cloud.

**Session lifetime test (running now)**
- Signed in once at 22:21. Then a read-only account-host + map-host read every 10 min for 6 h.
- **Result:** 36 of 36 checks passed on both hosts over 6 h (22:21 → 04:22), on that single sign-in, with cookies
  rolling on each reply. A session kept in use lasted past 2 hours, including on the account host. An idle session
  wasn't tested.
- Android's notes: the account host (join/leave/profile) drops `coulomb_sess` hours before the map host does, even while
  the cookie rolls (`Max-Age=7200` on every reply).

**Home Assistant**
- Version 2026.10.4.
- The Supervisor is present (Observer answers on 4357), so it's Home Assistant OS or Supervised and **add-ons are
  supported**.

**HearthKit**
- The ChargePoint decision engine (`ChargePointAuto.swift`: `cpAutoDecide`, `CpRun`, `CpCommand`, the wire format) and
  the ChargePoint client are plain Foundation, with existing `Glibc`/`FoundationNetworking` guards.
- The ChargePoint files themselves can build on Linux, but the HearthKit target as a whole can't: about 14 files use
  SwiftUI/UIKit/AppKit. See §8 for the target split.

**Apple**
- A server can update a Live Activity through APNs (`liveactivity` push type), using the activity's push token.
- On iOS 17.2+ it can also **start** one with a push-to-start token.
- Time-sensitive alerts break through Focus.
- `LiveActivityIntent` buttons run in the app process.

## 4. Approaches (owner picked A)

| | Where | Trade-off |
|---|---|---|
| **A — chosen** | **Home Assistant add-on** (a Docker container managed by the Supervisor, with a sidebar dashboard through Ingress) | Always on, home IP (DataDome-friendly). The phone already talks to HA. No extra port or sign-in. Needs HA OS/Supervised (confirmed). |
| B | A container on another always-on home machine (NAS) | Same IP benefit, but the phone needs a new address, a new auth and remote access. |
| C | Cloud | Reachable anywhere, but DataDome is likelier to block datacenter IPs, and the password lives off-site. |

## 5. The design

### 5.1 Parts

1. **Hearth Brain add-on**
   - A Swift 6 server on Linux, linking HearthKit, so the Auto engine is the **same code** the iPhone runs, not a third
     port.
   - Data in the add-on's `/data` (SQLite).
   - No ports exposed. The dashboard is served only through HA Ingress (HA's own admin sign-in).
2. **Dashboard**: a **"Hearth Brain" page in the owner's own HA web dashboard** (`ha-dashboard` repo, served at
   `/dashboard/` on HA), built from its components and `DESIGN.md` (owner: "look and feel should be like" that
   dashboard). See §5.6.
3. **iPhone changes**:
   - the command channel to the brain;
   - push registration;
   - Live Activity started and updated by push;
   - the "brain owns this run" mode.

### 5.2 Sign-in manager

- **Storing the password**
  - The owner enters the ChargePoint email and password once, on the dashboard's Sign-in section.
  - Stored in `/data/credentials` (mode 0600), excluded from HA backups (`backup_exclude`), and never echoed back.
  - "Change password" and "Forget" buttons.
- **Session use**
  - After sign-in, keep the cookie jar (`coulomb_sess`, `auth-session`, `datadome`) and roll `coulomb_sess` from every
    reply, as Android does.
  - The 180-day `auth-session` is **tried, not trusted**.
- **Detecting expiry** (per host, the same rule as `CpSessionPolicy.swift` and Android). Each host's lapse is its own
  logout kind:
  - **Map host 401**: the session is gone. Sign in again at once.
  - **Account host 401**: this host's session lapsed (Android sees it about 2 h in while the map host still works).
    Sign in again only when a call that needs the account host is due: join, leave, inline status.
  - **Portal host 401** (accept/snooze answers): sign in again at once.
  - Each lapse is recorded as a **logout** with the session's age and the host, then the brain signs in straight away.
  - The request that hit the 401 is retried once on the new session.
  - *Builder's call*: when an offer is pending, the brain checks the portal host with a cheap read about 30 s before
    acting, so an accept never waits on a sign-in.
- **Retries**: tries at 0 s, +20 s and +90 s.
  - If all three fail, the brain sends an **immediate time-sensitive push** to the initiating phone: "ChargePoint sign-in
    is failing — use the ChargePoint app". The dashboard turns red and the run is paused.
  - From then on it retries every 10 min until a sign-in succeeds or the owner presses "Sign in now".
- **Lockout guard (anti-goal)**
  - A reply meaning wrong password or account locked (4xx on the login call itself) stops retries at once and alerts.
    It never loops on a bad password.
  - A hard cap of 5 password sign-ins per hour.
  - DataDome challenges (403 with a DataDome body) count as "blocked" and are shown as their own reason.
- **Measuring lifetime**
  - Each session's start, end, age at end and refusing host go in a table.
  - The dashboard shows the longest, median and latest session age. This is the proof the owner asked for.

### 5.3 Runs, commands and Auto

- **A run** starts when the phone sends `join`, or `auto on` while already in line.
  - The run carries the **initiating device** (an id plus its push tokens).
  - It ends on Leave, Done, Auto off with no place in line, charging finished, or 12 h with no waitlist.
  - One run at a time. A new Join from another phone takes the run over, and the old phone is told.
- **Reading state**
  - While a run is active, the brain reads `user_status` (map host): every 30 s while in line, and every 5 s from 3 min
    before a known deadline through the offer window.
  - The account host is read only when needed (inline status, join/leave).
  - **No run active** (including all of Phase 1): one map-host `user_status` read every 5 min and one account-host
    profile read every 30 min.
    - This keeps lifetime numbers honest for each host.
    - It notices a waitlist joined elsewhere (shown and logged as "seen, not owned"; the brain doesn't act on it).
  - Rates are settings; values that DataDome tolerates are found by measuring.
- **Auto**: each reading feeds `cpAutoDecide` (HearthKit) with the run's `CpRun`.
  - Accept and snooze steps call ChargePoint.
  - Results go through `cpAfterAct`/`cpMergeAutoResult` exactly as on the phone.
  - Accept mode (Right away / Last 2 min) and alert preferences come from the phone with the Join, and can be changed on
    the dashboard.
- **Commands from the phone**: `join`, `leave`, `accept`, `snooze(minutes)`, `unsnooze`, `still`, `done`, `auto on`,
  `auto off`, `sign in now`. These are the `CpCommand` set that makes sense server-side.
  - Each carries a `request_id` (UUID), the device id and a sent-at time.
  - The brain runs commands one at a time, in order. A manual command pauses Auto's pending step, as `cpArmForCommand`
    does today.
- **Request lifecycle** (logged per request): `received` → `started` → each ChargePoint call (host, endpoint name, HTTP
  code, ms) → `finished(ok | failed: reason)`.
  - **Dropped** means: replaced by a newer command before it started, older than 2 min when received, or in flight
    when the brain restarted. The restart case is detected at boot from SQLite.
  - "Made it till the end" means reaching `finished`.

### 5.4 Phone ↔ brain channel

**Revised 2026-12-07** (builder's call, replacing "fire an HA event"). Events are stored in HA's database, which is
wrong for a password, and need an admin user. Instead the brain ships with a small companion HA integration,
`hearth_brain`. This is the standard add-on + integration pattern, as Music Assistant and Z-Wave JS use.

- **The integration**
  - Found automatically through Supervisor discovery.
  - Owns the HA entities (real entities with unique ids that survive restarts).
  - Serves authenticated HA views at `/api/hearth_brain/{snapshot,requests,command,credentials}`. These accept any HA
    user's token (OAuth or long-lived) and pass only **allowlisted HA users** through.
  - The allowlist starts with the user who set it up (the owner, per §9) and is edited in the integration's options.
- **Add-on API**: internal only (HA's private add-on network, never a host port), behind a shared secret handed over
  through discovery.
- **Phone and dashboard → brain**: Hearth and ha-dashboard call those views with the HA sign-in they already have. Works
  away from home wherever Hearth already reaches HA.
- **Password entry**: posts to `/api/hearth_brain/credentials`, which forwards it straight to the add-on. It's never an
  event, a state or a log line.

- **Brain → phone**
  1. **APNs pushes**, to the initiating device only:
     - Live Activity update pushes (with the activity push token);
     - a push-to-start, so the Live Activity appears even if the app is closed;
     - time-sensitive alerts (offer, accepted, snoozed, drive now, sign-in failing, run ended).
  2. **HA entities** `sensor.hearth_brain_*`, from the `hearth_brain` integration:
     - written by the integration; small attributes only (the full log comes from `/api/hearth_brain/requests`).
     - state plus attributes: run state, place, deadline, last request id and outcome, sign-in health.
     - Hearth reads it in the foreground and the widget reads it on refresh, so the app and the widget agree with the
       Live Activity.
- **Acknowledgement**: Hearth shows a command as sent and then done when the sensor or a push carries its `request_id`
  with `finished`. After 15 s without one it says the brain didn't answer, with the ChargePoint app as the way out.
- **APNs credentials**: an APNs auth key (`.p8`, key id, team id) uploaded on the dashboard and stored in `/data`
  (0600, backup-excluded). Hearth gets the Push Notifications capability. TestFlight uses production APNs.

### 5.5 The iPhone while the brain runs

- Join on the card, widget or Live Activity sends the brain the command, Hearth's push tokens and the Auto preferences.
- While `sensor.hearth_brain` says the brain owns the run, Hearth's own on-device Auto **stands down**: no accept or
  snooze from the phone engine. Manual buttons send commands to the brain. **This prevents double acts.**
- **Owner decision**: with the brain set up, Hearth on iOS no longer signs in to ChargePoint or reads it directly.
  - `sensor.hearth_brain` plus pushes carry everything the card, widget and Live Activity show today: the full
    `CpState`/snapshot.
  - Commands go only to the brain.
  - Hearth's ChargePoint sign-in on iOS becomes "Set up Hearth Brain".
- If the brain can't be reached (HA down, add-on stopped), Hearth says so, offers its on-device mode or the ChargePoint
  app, and doesn't act silently.
- A Settings row shows "Runs on: Home Assistant (Hearth Brain)", the brain's health and the last sync time.

### 5.6 Dashboard (a page in the owner's ha-dashboard app)

- It is a new page in `ha-dashboard`, with the same shell, navigation, tokens and components as the owner's
  other pages.
- Live data comes from `/api/hearth_brain/snapshot` (refreshed whenever a `sensor.hearth_brain_*` entity changes on the
  app's existing HA websocket). The request log and its timelines come from `/api/hearth_brain/requests`.
- Buttons post to the same `/api/hearth_brain/command` view as the phone.
- A real render with fixture data goes to the owner for sign-off before it's built.

Rough content:

```
┌ Hearth Brain ───────────────────────────── Signed in · session 3h12m ┐
│ NOW   #2 in line · Bldg 3 · 2 chargers      Auto: Right away  [ON]  │
│       [Leave] [Accept] [Snooze 60m] [Rejoin] [Auto off] [Sign in now]│
├ HEALTH (today / 7 days) ──────────────────────────────────────────── ┤
│ Requests 41 · finished 39 · failed 1 · dropped 1                     │
│ Logins 6 (1 failed) · Logouts 5 · Longest session 2h04m · median 1h58│
│ ChargePoint calls 2,310 · 401s 5 · 403s 0 · errors 2 · pushes 58/58  │
├ REQUESTS ─────────────────────────── [All|Failed|Dropped] [search] ─┤
│ 08:36:02 iPhone  accept   ✓ finished 1.2s  accept→200, status→200   │
│ 08:12:40 iPhone  snooze   ✗ failed  401 → re-signed in → 200 ✓      │
│ 07:55:10 brain   auto     ✓ snoozed (Auto)                          │
│   ▸ tap a row: the full timeline of calls, pushes and decisions     │
├ SIGN-IN ──── [Change password] [Forget] [Sign in now] ──────────────┤
│ sessions: start · end · age · refused by   (table)                   │
├ PUSH ──── device · tokens ok · last push · [Send test push]  ───────┤
└ SETTINGS ── read cadence · accept mode · alerts · retention ─────────┘
```

- **Every button** goes through the same command path as the phone (a request row with source "dashboard").
  - The dashboard is a second remote, not a special path.
- **Actions on the real account need the owner's go-ahead during development.** Before that go-ahead, the add-on ships
  in **observe-only mode** (a setting, on by default): it reads and logs, and command buttons are disabled.
- **Retention**: 90 days of requests and events (a setting). Counters are kept as daily totals forever.
- **Export**: download the events as CSV/JSON for analysis.

### 5.7 Logging and privacy

- Structured events in SQLite: requests, ChargePoint calls, decisions, logins, logouts, pushes, errors.
- Each event carries time, run id, request id, kind and fields.
- **Redacted**: no password, cookie, session, email or push token, ever. Device ids show as "iPhone (…4f2a)".
- The add-on's stdout logs (shown in HA's add-on Log tab) follow the same rules.

### 5.8 Distribution

- The add-on is a repository HA can add (Settings → Add-ons → Add-on Store → Repositories).
- Images are built by GitHub Actions for `amd64` and `aarch64`, and published to GHCR.
- Version bumps follow the add-on's `config.yaml`.

## 6. Phases

1. **Brain, observe-only**
   - Add-on skeleton, sign-in manager, lifetime tracking, state reading, SQLite log, full dashboard (buttons disabled),
     the `sensor.hearth_brain` entity.
   - Proves sign-in and session behaviour over days.
2. **Brain acts** (after the owner's go-ahead)
   - The command path and the Auto engine through HearthKit.
   - Dashboard buttons enabled.
   - Until Phase 3, the phone's own Auto must be off while the brain owns a run. The dashboard says so on every run
     start, which prevents double acts.
3. **iPhone joins**
   - Command channel, push registration, push-started and updated Live Activity, stand-down mode, Settings row.
   - Ships as a TestFlight build.
4. **Hardening**
   - Restart recovery, cadence tuning from real data, failure drills (wrong password, DataDome block, HA restart, phone
     offline).

## 7. Testing

- HearthKit's existing engine tests also run on Linux in CI.
- Brain unit tests: sign-in state machine (expiry → re-sign-in, 3 staggered tries, lockout guard, DataDome), request
  lifecycle (finished/failed/dropped incl. restart), single-run ownership, redaction (a test fails if a known secret
  string appears in any log or event).
- ChargePoint is faked by a local stub server with recorded reply shapes. No test talks to the real account.
- iPhone: tests for command encoding, stand-down when the brain owns the run, and acknowledgement timeout copy.
- Owner-approved live checks only: observe-only first; acting only with a go-ahead.

## 8. Left to the builder

- HearthKit is one target, and about 14 files in it use SwiftUI/UIKit/AppKit.
  - Split out a Foundation-only target (for example `HearthCore`: the ChargePoint engine, client, wire format and
    session policy) that both HearthKit and the brain depend on.
  - The iOS app's behaviour must not change. Its tests prove that.

- Swift server and libraries (prefer battle-tested ones: e.g. Vapor or Hummingbird, a maintained SQLite library, an
  APNs library such as APNSwift), and the dashboard's front-end approach.
- Database schema, event names and the exact sensor attributes.
- Exact cadence defaults within §5.3, and how the stub ChargePoint server is built.

## 9. Open questions for the owner

1. **Answered (tested 2026-12-07 22:37):** a password sign-in from the Mac did **not** sign out the owner's ChargePoint
   app (it was closed, reopened and refreshed, and stayed signed in). Sessions are not exclusive, so the brain uses its
   own device identity (its own `udid`, kept in `/data`), and "use the ChargePoint app" stays a valid fallback.
   The other direction holds too: the 22:21 test session still answered 200 on both hosts at 22:41, after the 22:37 sign-in.
2. **Answered (owner, 2026-12-07):** once the brain is set up, the iPhone gets ChargePoint **only through the brain**.
   No phone sign-in at all, and the card, widget and Live Activity show the brain's data. **Android is unchanged**
   ("it's working great right now").
3. **Answered:** control is limited to the owner's **Home Assistant user** (the allowlist in §5.4 starts with only that
   user).
