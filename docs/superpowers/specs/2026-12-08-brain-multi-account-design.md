# Hearth Brain: several accounts, one phone route (design)

Status: **draft — build after the single-account soak** · 2026-12-08 · builds on `2026-12-07-cp-brain-design.md` ·
target: brain 0.3.0 (after 0.2.3's `checkPlugs`)

## 1. What changes, in one paragraph

Today the brain serves one ChargePoint account, and the iPhone reaches it through Home Assistant with an HA sign-in.
After this change the brain serves **up to 5 accounts, the owner's included**, where one account is one Hearth
install. **Every phone talks to the brain only through a Cloudflare Tunnel hostname** (`brain.<owner domain>`), using
a per-install key it got by pairing. Home Assistant becomes the **owner's admin window only**: it lists the accounts,
can pause or remove them, and creates invites. No phone uses an HA login or token for ChargePoint, and friends never
get any HA access.

## 2. Approaches considered (owner picked A)

| | Route | Verdict |
|---|---|---|
| **A, chosen** | **Every phone → Cloudflare Tunnel → a narrow client API.** HA is admin only. | One code path and one auth for every install; friends never touch HA. |
| B | Every phone → HA, friends get HA users on the allowlist | Rejected: "I don't want to give my home to strangers". An HA user sees far more than ChargePoint. |
| C | Owner via HA, friends via the tunnel | Rejected: two transports and two auth systems, and the owner's phone would become the untested special case. |

## 3. Threat model

| Threat | What stops it |
|---|---|
| **Tunnel exposure** (the client API is on the internet) | The tunnel points at a **separate listener (port 8100) that serves only `/client/v1/*`**. The admin API (8099) is not on it, and a misrouted tunnel still meets the admin bearer. A Cloudflare WAF rule blocks every other path, and a rate-limit rule caps each IP. Bodies are capped at 4 KB. HA itself is **not** published on the tunnel. |
| **Cloudflare sees traffic** (TLS ends at its edge) | We trust it not to tamper. ChargePoint passwords are still **sealed to the brain's public key (HPKE)** inside the TLS body, so no edge log or inspection ever holds one in the clear. |
| **Key theft** | The key is 32 random bytes, kept in the Keychain as this-device-only (no iCloud, no backup). The brain stores only its SHA-256. A stolen key reaches **only that account**: no account id is ever in a URL (the key *is* the account), so one account can't name another. The owner removes the account, or the phone rotates its key. |
| **A friend's phone is compromised** | The attacker gets that friend's own snapshot and commands, nothing else. The password is never echoed. Limits stop them using the brain to try passwords from the home IP: each account's 5-sign-ins-an-hour cap, 5 credential changes a day per account, and a brain-wide sign-in cap (§6). Per-key rate limits keep one key from eating the IP's budget. The owner can pause the account at once. |
| **Replay** | TLS end to end to the edge, and then the tunnel. Commands carry a `requestId` (a duplicate id is answered, never re-run), and a command more than 2 min old is dropped. Both rules exist today. |
| **Brute-forcing a pairing code** | 8 characters of Crockford base32 (40 bits), single use, 15 min. At most 5 tries a minute per client IP (`CF-Connecting-IP`, trusted only on port 8100), and at most 20 failed tries in 15 min brain-wide. Past that, **every open invite is voided** and the Brain page says so. |

## 4. Client API (port 8100, via the tunnel; `Authorization: Bearer <install key>`)

- `POST /client/v1/pair` *(the one route without a key)* `{code, installId, deviceName, deviceModel, appVersion}` →
  `{key, nickname}`.
  - If the reply is lost, the same `installId` may redeem the same code again within 5 min and gets a fresh key (the
    first one is revoked). Any other retry is refused.
- `GET /client/v1/snapshot`: this account's phone view: run, place, offer, Auto, sign-in health, plug counts and their
  age, and the outcome of recent requests.
  - Served from memory. **It never causes a ChargePoint call**, so polling it costs the home IP nothing.
- `POST /client/v1/command`: today's command set and rules, including `checkPlugs` (0.2.3: a 2-min cooldown; inside it,
  the reply carries the last counts and their age).
  - `source` is always `iphone`. `watchOnlyOn`/`Off` aren't accepted here (§5).
- `PUT /client/v1/settings` (location, accept mode, alerts) and `GET /client/v1/locations?lat=&lon=`: today's rules,
  per account.
- `GET /client/v1/brain-key`, then `PUT /client/v1/credentials {sealed}` or `DELETE /client/v1/credentials`.
- `PUT /client/v1/push` `{apnsEnvironment, deviceToken?, activityToken?, pushToStartToken?}`.
- `POST /client/v1/key/rotate` → `{key}`. The phone rotates every 90 days. The old key keeps working until the new
  one is first used, or for 10 min.
  - `DELETE /client/v1/key`: "Leave this brain". It removes the account, as the owner's Remove does.
- Refusals: `401 {"error":"not-paired"}`, `401 {"error":"removed"}` (revoked key hashes are kept for 30 days so the
  phone can say why), `423 {"error":"paused"}` (on every call except snapshot and
  Leave), `429` with `Retry-After`, and today's 409/503 words.
- **Rate limit per key**: 120 calls/min, 20 commands/min and 6 location searches/min.

## 5. Admin API (port 8099, existing shared bearer, reached only by the `hearth_brain` integration)

- `GET /v1/accounts`: per account, only these fields: id, nickname, device name and model, app version, state (active,
  paused, unpaired), status from its last reading (signed in, in line, charging, Auto on), sign-ins/logouts (today,
  7 d), requests, failures and dropped (today, 7 d), and last seen.
  - **Never an email, password, token, site or push token.**
- `GET /v1/accounts/{id}/requests?filter=&limit=`: time, command, source, outcome and duration. No site names.
- `POST /v1/accounts/{id}/pause`, `/resume`, and `/watch-only {on}`.
- `DELETE /v1/accounts/{id}`: revokes the key, stops the account's runtime (its in-flight call finishes), then deletes
  its directory.
- `POST /v1/invites {nickname, accountId?}` → `{code, expiresAt, host}`, shown once. A given `accountId` re-pairs that
  account (a new phone, or a reinstall): it keeps its credentials and history, and the old key is revoked on
  redemption. It's refused until the `public_host` option is set (§9).
  - Also `GET /v1/invites` and `DELETE /v1/invites/{id}`.
  - Refused when accounts plus open invites would pass 5.
- `GET /v1/brain`: version, IP-gate load, DataDome breaker state and brain-wide sign-ins.
- `PUT /v1/push-key`: the APNs `.p8` key, as in the 12-07 design. It's one per app, not per account.
- **Transition:** today's `/v1/snapshot`, `/requests`, `/command`, `/locations`, `/settings` and `/credentials` keep
  working and mean account #1. That lets the owner's current phone build and the dashboard keep working.
  - Once the owner's phone has paired, admin credential entry (`POST /v1/credentials`) is **removed**. From then on,
    passwords come only from phones.
- The integration wraps all of this in allowlisted HA views under `/api/hearth_brain/admin/…` (same allowlist as today).
  The phone-facing HA views are deleted in the release after the owner's phone has paired.

**Watch-only and pause are owner-only switches.** A new account starts watch-only. The owner turns acting on per
account in HA once that friend is set up, the same go-ahead rule as the 12-07 design. Pause stops all ChargePoint
calls for the account: Auto stops; the brain never leaves the line for anyone. The phone is told by a push and by its
next snapshot.

## 6. One engine, N accounts, one IP

- **Shape.** Today's `BrainRuntime` becomes `AccountRuntime`, built from an `AccountContext` (id, directory, its own
  credential store, session, sign-in machine, settings, run, event store and command queue).
  - A new `AccountHost` actor loads `accounts.json`, starts and stops runtimes, maps a key hash to its runtime, and owns
    pairing.
  - Shared by all accounts: the clock/NTP gate, the `SecretRegistry` (so stdout redaction covers every account's
    secrets), the HTTP client and the **IP gate**.
  - The HearthCore engine (`cpAutoDecide` and friends) is unchanged code; each runtime owns one instance of its state.
- **The IP gate.** Every ChargePoint call from every account goes through one actor. Each account still makes one call
  at a time, as today. Brain-wide:
  - **Lanes**, served in this order:
    1. offer-window acts and deadline reads;
    2. join/leave and the sign-in they need;
    3. run reads;
    4. `checkPlugs`, location searches and idle reads.
    - Lane 1 never waits behind a lower lane.
  - **Pace:** at most 2 calls a second brain-wide (a token bucket, burst 4). The worst case is 5 accounts in deadline
    windows at once, which is about 1 call a second.
  - **Stagger:** each account's periodic reads are offset by (its slot × period ÷ 5), so accounts never read in the
    same second.
  - **Sign-ins:** each account keeps 5 per rolling hour. On top of that, **10 per rolling hour brain-wide, at least 60 s
    apart**. A lane-1 re-sign-in may skip the spacing, but never the caps. The history is kept in `/data/gate.json`.
  - **DataDome breaker:** DataDome judges the IP, not the account. So a DataDome 403 on any account stops lanes 3–4
    for every account, for 10 min and then doubling up to 2 h. Lanes 1–2 still get one try each. The Brain page shows
    "Home IP challenged".
- **Pacing per account** is unchanged during a run (30 s in line, 5 s around deadlines). Plug counts are read only on
  `checkPlugs`.
  - Idle accounts follow 0.2.3's idle rule.
  - An account whose phone hasn't called for 7 days, and that has no run, makes **no** ChargePoint calls until the
    phone calls again.
- **Device identity:** each account has its own ChargePoint `udid` (`device.json`), so ChargePoint never sees one
  device signing in to 5 accounts. Account #1 keeps today's.

## 7. Storage (`/data`)

```
master.key            32-byte key-encryption key, 0600          backup: excluded
secret                admin bearer (today's)                     backup: excluded
transport.key         HPKE private key for sealed passwords      backup: excluded
accounts.json         id, nickname, owner flag, state, key hashes (current + rotating), device info,
                      created/paired/last-seen (last seen flushed at most once a minute)   backup: kept
invites.json          code hash, target account, nickname, expiry, used-by installId       backup: kept
revoked.json          revoked key hashes, 30 days                                         backup: kept
gate.json             brain-wide sign-in history (the brain-wide cap)                     backup: kept
accounts/<id>/        0700, one per account
  dek.wrapped         the account's data key, AES-GCM wrapped by master.key   backup: excluded
  credentials.sealed  email + password, AES-GCM under the data key, with AAD = account id + revision   excluded
  session.json · push.json · brain.sqlite                                      excluded (as today)
  signin.json · device.json · settings.json · run.json                         kept (as today)
```

- Every file is 0600 and written atomically (`OwnerOnlyFile`). `backup_exclude` gains the `accounts/*/…` globs.
- **Remove** deletes the account's directory. Without its `dek.wrapped`, any copy of the credentials is unreadable.
- After an HA restore, accounts and keys survive but the credentials don't (as today): each phone is asked to sign in
  to ChargePoint again.
- Honest limit: `master.key` sits beside the data. Encryption protects against a leaked file or backup, not against
  root on the HA host.
- Crypto comes from **swift-crypto** (AES-GCM, HPKE) on the brain and **CryptoKit** on iOS 17. Nothing hand-rolled.

## 8. Migration (the first boot of 0.3.0)

1. If there is no `accounts.json` but today's files are present, create **account #1**: a random id, the owner flag,
   nickname "Owner", and **its current watch-only setting kept** (new accounts default to ON).
2. Move `session/signin/device/settings/run.json` and `brain.sqlite` into `accounts/<id>/`. Seal `credentials.json`
   into `credentials.sealed`, then delete the plaintext.
   - The work happens in `accounts/<id>.migrating`, renamed when complete, so a crash simply reruns the migration.
3. Account #1 is **unpaired** until the owner redeems an invite created with "Pair my phone (account #1)". Until then
   the transition routes in §5 drive it.
4. There is no downgrade path: the release notes ask for an HA backup before updating.

## 9. Cloudflare Tunnel: what the owner does once

1. Have a domain on Cloudflare (the free plan is enough).
2. Zero Trust → Networks → Tunnels → create a tunnel, and copy its token.
3. Install the community **Cloudflared** add-on (`brenner-tobias/addon-cloudflared`), paste the token, and leave its HA
   hostname option **empty**, so HA itself isn't published.
4. In the tunnel, add one public hostname: `brain.<domain>` → `http://local-hearth-brain:8100`. Nothing else.
5. WAF:
   - a custom rule: block requests to `brain.<domain>` whose path doesn't start with `/client/v1/`;
   - a rate-limit rule: about 100 requests per 10 s per IP.
6. Set the brain add-on's new option `public_host: brain.<domain>`, so invites carry it.
7. Add each friend as a TestFlight tester (an external group, whose first build needs Beta App Review).

## 10. iPhone changes

- **Transport:** a new `BrainClient` in HearthCore replaces the brain calls in `HaBrain.swift`.
  - It keeps the same surface (snapshot JSON, command, settings, locations, credentials) and adds pairing, push,
    `checkPlugs` and key rotation.
  - The base URL is `https://<host>/client/v1`, and the key is read from a Keychain item shared with the widget and
    Live Activity extensions (an access group, `AfterFirstUnlockThisDeviceOnly`).
  - `CpBrainCommand` already takes closures, so it's built from `BrainClient` instead of `HaClient`.
  - `HaBrainProbe` becomes `BrainProbe`: paired, not paired, removed, paused, unreachable or no answer.
  - The iPhone code on `feat/hearth-iphone-on-brain` is the starting point.
- **Pairing UI:** Settings → ChargePoint → "Connect to Hearth Brain".
  1. Open the invite link `hearth://brain-pair?host=…&code=…` (or scan its QR), or type the host and code.
  2. Name this phone (filled with the model). iOS gives apps only "iPhone" as the device name without an Apple
     entitlement, so the name is typed.
  3. Sign in to ChargePoint (the password is sealed and sent to the brain), then pick a location.
  - Below that: "Leave this brain", plus clear states: "Waiting for the home's owner to allow actions"
    (watch-only), "Paused by the home's owner" and "Removed".
- **Friends' installs have no Home Assistant at all.** Hearth needs a ChargePoint-only setup that skips HA onboarding,
  where the other home tiles stay hidden.
  - The owner's other tiles (lights, thermostat and so on) keep their own HA sign-in. Only ChargePoint leaves HA.
- The 12-07 design's fallbacks stand: when the brain can't be reached, Hearth says so and offers the ChargePoint app.

## 11. Dashboard (the ha-dashboard Brain page)

```
┌ Accounts 3 of 5 ─────────────────────────────────── [Invite] ┐
│ Owner · Rohit's iPhone (iPhone 16 Pro)  in line #2 · Auto on  │
│   seen 12 s ago · sign-ins 2 / logouts 1 · 41 req, 1 failed   │
│ Sam · Sam's phone (iPhone 15)  signed in · watch-only         │
│   seen 3 h ago · 6 req · [Allow actions] [Pause] [Remove]     │
├ Home IP ─ calls 0.3/s · sign-ins 3 of 10 this hour · DataDome ok ┤
└ Invites ─ K7QM-2XTD for "Alex" · expires 14:32 · [Cancel] ─────┘
```

- Invite asks for a nickname (or "Pair my phone (account #1)"), then shows the code, a QR and a share link, once.
- Remove asks for confirmation ("deletes their saved ChargePoint sign-in").
- A row opens that account's request log. Owner-only action buttons stay on account #1's card.
- The dashboard's sign-in form and location picker go away once the owner's phone has paired: those move to the
  phone.
- The integration adds one HA device per account (a status and last-seen sensor, and a Paused switch), named by
  nickname only. A real render with fixture data goes to the owner before it's built, as before.

## 12. Tests that prove it

- **Isolation:** for every client route, key A can never read or change account B, and an unknown key or a revoked one
  gets 401.
- **Pairing:** a code works once, expires after 15 min, the brute-force void triggers, and the lost-reply retry works.
- **Migration:** from a 0.2.x `/data` fixture, including a crash mid-move.
- **IP gate:** lane order, the brain-wide sign-in cap and spacing, the DataDome breaker and the stagger.
- **Removal** leaves no files behind. **Redaction:** no key, code, push token, email or password appears in any log or
  admin reply.

## 13. Left to the builder

- **Prerequisite:** APNs sending (phase 3 of the 12-07 design) is built per account: the tokens are in that account's
  `push.json`, and pushes go only to them.
- Exact JSON shapes and error words beyond the ones named here; the SQLite changes; and HA entity ids.
- Tuning the gate numbers from real data: keep them as settings, and stay within the caps in §6.
- Checking the Cloudflared add-on's current option names, and swift-crypto's HPKE on Linux arm64/amd64, against
  their docs before building.
- The Keychain access-group wiring, the model-name mapping, and the ChargePoint-only onboarding screens. Screens need
  a mock signed off first.

## 14. Open questions to settle after the soak

1. "No phone uses an HA token" is read as **for ChargePoint only**. The owner's other Hearth tiles keep using HA. Is
   that right?
2. Do you already have a domain on Cloudflare for `brain.<domain>`?
3. Which of the soak's dashboard refinements should the per-account cards reuse? Should the admin view show anything
   beyond the fields in §5?
4. Did the soak show the idle status read is worth keeping? Is the 7-day dormancy rule right?
5. Confirm the IP gate's numbers (2 calls a second, 10 sign-ins an hour brain-wide) from the soak's real call counts
   and any DataDome challenges.
6. Watch-only stays owner-only per account, and the owner can't act on a friend's account from HA. Do both stay that
   way?
