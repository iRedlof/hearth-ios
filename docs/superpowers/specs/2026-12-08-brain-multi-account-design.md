# Hearth Brain: several accounts, a sandbox, one phone route (design)

Status: **approved direction (owner, 2026-12-10)** · builds on `2026-12-07-cp-brain-design.md` · target: brain
0.3.0, integration 0.3.0 · plan: `docs/superpowers/plans/2026-12-10-brain-multi-account.md`

## 1. What changes

- **One brain process serves several ChargePoint accounts.** Accounts are data.
  - Each account is isolated: its credentials (encrypted at rest), settings (acceptMode, alerts, location,
    watch-only), Auto run, request log, sign-in machine (its own 5/h cap and DataDome hold), push devices and alerts.
- **One shared ChargePoint gate per process** paces every call from the one home IP. A DataDome block on any account
  backs off background work for all accounts.
- **Phones still reach the brain through Home Assistant.** The owner's iPhone controls its account fully from the
  app.
- **A second add-on instance, the SANDBOX** (`hearth_brain_sandbox`, page `/dashboard/brain-sandbox`), runs the
  same image and holds only the test account. Every release goes to the sandbox first, passes the live E2E there,
  and only then is promoted to production.

## 2. Approaches (owner picked A)

| | Shape | Verdict |
|---|---|---|
| **A, chosen** | **One multi-account engine per instance, plus a sandbox instance** | One process owns the home IP, so one gate can pace and back off for every account. The sandbox is the same engine with stricter limits, so "tested" means the same image. |
| B | One add-on per account | Rejected. N processes can't share a pacer or a DataDome breaker without cross-process locking. N slugs, N config entries and N pages to keep in step. Each friend means a Supervisor install. |

Deferred: the Cloudflare tunnel and friend installs (the 12-08 draft's client API, invites and HPKE). §9 keeps
the route open for them.

## 3. Instances

| | Production | Sandbox |
|---|---|---|
| Slug / host | `local_hearth_brain` / `local-hearth-brain` | `local_hearth_brain_sandbox` / `local-hearth-brain-sandbox` |
| Role | `HEARTH_BRAIN_ROLE=production` (config.yaml `environment`) | `HEARTH_BRAIN_ROLE=sandbox` |
| Accounts | up to 5, never `test` | exactly 0 or 1, always `test` |
| Version | only versions with a sandbox pass record (§8) | the newest build |

- The role is fixed by the add-on's config.yaml, not by a user option. An unknown or missing role means **sandbox**
  (fails safe).
- **Sandbox limits** are compiled in, not options:
  - no reads at all without a run;
  - in a run, 60 s in line and 10 s near a deadline;
  - 1 call per 3 s;
  - sign-ins: 3 per rolling hour and 6 per day, and never a background re-sign-in outside a run;
  - `autoOn` expires after 45 min and a run ends after 3 h;
  - while production reports a DataDome hold, the sandbox makes **no** ChargePoint call.
- **No account in both instances.** On every credential save, the integration takes
  `HMAC-SHA256(integrationKey, lowercased trimmed email)` and refuses the save with 409 `account-in-other-instance`
  when the other entry holds that fingerprint. The fingerprints live in HA `.storage/hearth_brain.accounts`.
  - The brain never sees a fingerprint. Within one instance, it refuses a second account with the same email.

## 4. Engine shape (brain)

- `BrainRuntime` becomes **`AccountRuntime`**, built from an `AccountContext`: id, directory, `SealedCredentialStore`,
  session, `SignInMachine`, settings, run, `EventStore`, `PushCenter` tokens and its own `CommandQueue`.
  - Its logic is unchanged: one call at a time per account, and today's cadence and rules.
- **`AccountHost`** (an actor) loads `accounts.json` and starts and stops the runtimes. It resolves an `installId` or
  an account id to a runtime.
- **Shared by every runtime:** the clock/NTP gate, the `SecretRegistry`, `CpHTTPClient`, the APNs key and the
  **`ChargePointGate`**.
- **Gate:** every ChargePoint transport is wrapped by `ChargePointGate.transport(for:)`. The lane comes from a task
  local that the runtime sets at each call site. An unset lane is lane 4.
  - **Lanes, served in this order:**
    1. offer-window acts and deadline reads;
    2. join/leave/stop and the sign-in they need;
    3. run reads;
    4. checkPlugs, location searches and idle reads.
    - Lane 1 never waits behind a lower lane.
  - **Pace:** production allows 2 calls/s brain-wide (burst 4); the sandbox allows 1 call per 3 s.
  - **Stagger:** periodic reads are offset by slot × period ÷ 5.
  - **Sign-ins:**
    - per account: today's 5/h cap and DataDome `BlockHold` (1/2/4 h);
    - brain-wide: 10/h, at least 60 s apart. A lane-1 sign-in may skip the spacing, never the cap.
  - **DataDome breaker** (the IP's, in `gate.json`): any DataDome 403 holds lanes 3–4 **and every background sign-in**
    for all accounts. The hold is 10 min, then doubles up to 2 h.
    - Lanes 1–2 and the owner's "Sign in now" get one try per hold step.
    - The hold is exported as `GET /v1/brain` `ipHold`, and the integration relays it to the other instance (§6).
- An account whose phone hasn't called for 7 days, and that has no run, makes no calls until the phone calls again.
- Each account gets its own ChargePoint `udid`.

## 5. Storage (`/data`, every file 0600 and atomic)

```
master.key  secret  gate.json  accounts.json                     (master.key, secret: backup excluded)
accounts/<acc_id>/  dek.wrapped  credentials.sealed  session.json  push-tokens.json  brain.sqlite   (excluded)
                    signin.json  device.json  settings.json  run.json                             (kept)
apns-key.json (excluded, one per app)    legacy-0.2/ (the archived single-account files, no secrets; kept)
```

- **`accounts.json`:** per account: id (`acc_` + 8 Crockford base32), nickname, `test`, state (`active` or
  `paused`), bindings `[{installId, deviceModel, appVersion, haUserId, boundAt}]`, createdAt and lastSeen. It holds no
  email.
- **Credentials:** AES-GCM (swift-crypto) under a per-account data key. The data key is wrapped by `master.key`, and
  the AAD is account id + revision.
  - Remove deletes the account's directory.
  - Honest limit: `master.key` sits beside the data. Encryption guards a leaked file or backup, not root on the host.

## 6. Routes

**Brain (port 8099, the existing shared bearer, called only by the integration):**
- **Admin:**
  - `GET /v1/brain` → `{version, role, maxAccounts, accounts, gate{callsLastMinute, signInsThisHour, signInCap}, ipHold{held, until, cause}}`.
  - `PUT /v1/ip-hold {until, source}`: the relayed hold from the other instance.
  - `GET /v1/accounts`: summaries, never an email, password, token, site or push token.
  - `POST /v1/accounts {nickname}`.
  - `PATCH /v1/accounts/{id} {nickname?, paused?}` and `DELETE /v1/accounts/{id}`.
  - `DELETE /v1/accounts/{id}/bindings/{installId}`.
- **Per account:** `/v1/accounts/{id}/{snapshot, requests, command, credentials, locations, settings, push/register}`,
  with today's bodies and rules.
- **Phone:** `/v1/phone/{…same…}`, plus:
  - `GET /v1/phone/link`: this install's account, or the unbound accounts and whether one can be created;
  - `POST /v1/phone/link {accountId | create:{nickname}, deviceModel, appVersion}`;
  - `DELETE /v1/phone/link`.
  - **Account mapping.** The account is resolved from the header `X-Hearth-Install` (a lowercase UUID, the app's
    existing `installId`). With no binding, the answer is 409 `not-bound`.
  - `watchOnlyOff` on a phone route needs `"confirmed": true`.
- **Legacy** `/v1/{snapshot, …}` act on the account bound first, and are removed in 0.3.1.

**Integration (HA views, `requires_auth`, the existing `allowed_users` check on every view):**
- `/api/hearth_brain/{instance}/…` (`production` | `sandbox`) maps to that instance's config entry.
  - The unprefixed `/api/hearth_brain/…` means production (today's phone and dashboard builds).
- `…/{instance}/phone/…`: the integration strips every caller `X-Hearth-*` header. It then sets `X-Hearth-Install`
  from the app's `X-Hearth-Install` header (it must be a valid UUID, or 400) and `X-Hearth-User` from the HA user.
- `…/{instance}/admin/…` covers the brain, the accounts and the account routes.
- A brain that answers 404 on `/v1/phone/*` (0.2.x) is relayed as 501 `{"error":"brain-too-old"}`, so the new app
  falls back to the legacy routes.

**How a phone maps to an account (my call for now):**
- An allowlisted HA user's app links its own install from the phone: it creates an account, or picks an unbound one.
- Re-linking an account that is already bound needs an Unlink on the Brain page first.
- Today every allowlisted user is the owner, and an HA token can already reach the admin views. A dashboard pairing
  step would add friction without adding security.
- The tunnel later swaps "allowlisted HA user + installId" for "per-install key" and resolves to the same
  `AccountRuntime`.

## 7. Clients

- **iPhone** (Settings → ChargePoint, brain mode), all through HA and never stored on the phone:
  - link (create "Main", or pick);
  - Auto;
  - accept mode;
  - alerts;
  - location: MapKit place search → `locations?lat&lon` → set;
  - watch-only (turning it off needs a confirm dialog);
  - ChargePoint sign-in: save, change, forget, sign in now.
  - Release builds use `production`; Debug, Simulator and UI-test builds use `sandbox`. There is no in-app switch
    in Release.
- **Dashboard:**
  - `/dashboard/brain`, headed "Production", and `/dashboard/brain-sandbox`, headed "SANDBOX · test account" with an
    amber band.
  - Each page has an Accounts card (nickname, linked phone model, state, last seen, request counts; no emails) and a
    Home IP card (`/v1/brain`).
  - Picking an account shows today's cards for it.
  - Admin actions: add an account, pause, unlink a phone, remove (with a confirm).

## 8. Release flow and migration

**Promotion gate.**
- `ha/hearth_brain_sandbox/config.yaml` tracks `BrainVersion.current`. Production's config.yaml version changes only
  in a promote commit.
- CI fails a production version that lacks `ha/releases/<version>.json`
  `{version, imageDigest, sandboxE2E: "passed", runAt, checks[]}`. That file is written by `scripts/brain-e2e.sh`
  against the sandbox, and the digest must equal the one published.

**Migration, in this order, so the owner's phone keeps a working route throughout:**
1. Ship integration 0.3.0 and the dashboard. Both work with production 0.2.15 (unprefixed routes and a single
   entry). The phone is unchanged.
2. Install the sandbox add-on (0.3.0) and confirm its second config entry. On `/dashboard/brain-sandbox`, add
   account "Test" and re-enter the test password.
   - Production 0.2.15 keeps the test account, watch-only, with Auto off.
   - No acting on production until step 5.
   - This is the one allowed overlap: 0.2.15 has no fingerprint, so §3's check can't refuse it. Step 5 ends it.
3. Run the sandbox live E2E, and write the pass record.
4. Install the new iPhone TestFlight. It sees `brain-too-old` on production and keeps using the legacy routes.
5. Promote 0.3.0 to production. The first boot:
   - archives the single-account files into `legacy-0.2/`;
   - **deletes** `credentials.json` and `session.json` (the test account leaves production);
   - carries the IP-level DataDome history into `gate.json`;
   - creates no account.
6. On the phone: "Set up ChargePoint on Hearth Brain" creates account #1 "Main", bound to this install. Sign in
   with the MAIN account and pick a location. Watch-only stays on until the owner turns it off.
   - The only gap is the minutes between steps 5 and 6.
7. 0.3.1 removes the legacy routes once the phone has used the phone routes.

There is no downgrade: the release notes ask for an HA backup first.

## 9. Later: the tunnel

The 12-08 draft's tunnel, client API, invites and HPKE-sealed passwords remain the plan for friends. They add a port
8100 listener whose key resolves to an `AccountRuntime` through `AccountHost`, exactly as `X-Hearth-Install` does here.

## 10. Tests that prove it

- **Isolation:** for every phone and account route, install A never reads or changes account B.
- **Sandbox hard rules:** the role fails safe, there is at most 1 account, the cross-instance fingerprint refusal,
  and no calls without a run.
- **Gate:** lane order, the pace, the brain-wide sign-in cap and spacing, the breaker and the relay.
- **Migration:** from a 0.2.15 `/data` fixture, including a crash mid-move.
- **Promotion gate:** CI refuses production without a pass record.
- **Removal** leaves no files. **Redaction:** no email, password, token or installId appears in any log or admin
  reply.
