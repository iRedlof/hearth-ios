# Testing Hearth Brain

All automated, Simulator and agent testing of the brain targets the **sandbox** instance
(`local_hearth_brain_sandbox`, `/api/hearth_brain/sandbox/…`), which holds only the ChargePoint
**test** account. Production (`local_hearth_brain`) is touched only by the owner and by
`scripts/brain-promote.sh`.

## The rules

1. **Only the sandbox.** No test, script, Simulator build or agent acts on production, and none
   ever signs in to, or acts on, any of production's accounts. The owner's MAIN account is signed in
   to only by the owner, on the phone.
2. **At most 2 live E2E runs an hour.** `scripts/brain-e2e.sh` counts every run, passed or not, and
   refuses a third (exit 75). Each run is real ChargePoint traffic from the home IP.
3. **Stop on any DataDome hold.** If the sandbox or production reports one (an `ipHold`, a
   `blocked` sign-in or a held sign-in), the script stops at once (exit 69) and refuses later runs
   for at least 2 hours, or until the hold's end if later. Don't delete the marker
   (`~/.local/state/hearth/brain-e2e/hold-until`) to get around it, and don't retry by hand. Tell
   the owner. An unreadable marker also refuses: check with the owner before removing it.
4. **Never send credentials.** The script never posts credentials. The owner enters the test
   password once, on `/dashboard/brain-sandbox`. If the account is signed out, the script sends at
   most one "Sign in now". It never signs in after a rejected or capped sign-in, or when there are no
   saved credentials.
5. **Auto only under watch-only.** The brain takes Auto on only with a place in line at the saved
   location. So the script turns Auto on only while in line and while watch-only is on, so Auto
   can't take a step, and turns it off before watch-only ever goes off. The script refuses either
   command otherwise, and the clean-up keeps the same order.
6. **Never hold a charger: in line at most 30 s, and out at once on an offer** (hard rule,
   2026-12-18, after a live test join held a real public charger for ~3.5 min).
   - A watchdog runs on every snapshot read while the join may hold a place. The snapshot is
     read every second while in line; these are brain GETs, not ChargePoint calls.
   - The moment an offer shows (`ACCEPT_PENDING` in the place, the run or the target), or
     **22 s** after the join was sent, the script prints `LEAVING NOW`, fails the run, and its
     exit trap sends the leave at once. A leave takes 4-5 s live, so it also ends before 30 s.
   - Check 9's leave names the snapshot's target (0.3.42). It is only tried with 5 s left before
     that time. When it is refused, or hasn't ended after 15 s or by the 22 s, a plain leave
     follows at once and the check fails.
   - A leave counts only once the snapshot shows no place. Otherwise the clean-up leaves again, at
     most twice.
   - While a place may be held, no call waits over 5 s.
   - Auto is turned off first, if it was on; that waits at most 10 s and makes no ChargePoint
     call. The trap doesn't wait for a running join: the leave waits behind the join in the
     brain's queue.
   - That leave, and the watch-only off it needs, goes **even during a DataDome hold**. A held
     public charger outweighs one more ChargePoint call, and the brain's own gate still decides. It
     also goes when production's snapshot can't be read. The sandbox's own role is always checked.
   - The script can only see an offer the brain has read. The brain re-reads a run's line every
     60 s in the sandbox, so the 22 s limit is the real protection.
7. **Leave it as you found it.** Every exit leaves the test account out of line, with Auto off,
   watch-only on and its accept mode unchanged. A join that is still running when a step fails is
   given time to settle, and the place it took is then left. If that can't be done, or the line
   state can't be seen, the script says `ATTENTION` and you fix it on `/dashboard/brain-sandbox`.

**Production's holds stop the sandbox run, too.** Production and the sandbox share the home IP.
While production still runs 0.2.x (Task 9 steps 2–5) it has no `GET /v1/brain`, so the
integration's cross-instance DataDome relay can't pass production's holds to the sandbox. So the
script reads production's legacy snapshot (`GET …/production/snapshot`, read-only, with no
`client`, so no reader is recorded). It does this before the run, between checks and before every
step that makes ChargePoint calls. It stops (exit 69, with the hold marker, as for a sandbox hold)
when production shows any of these:

- sign-in health `blocked` or `capped`;
- a `signInHeldUntil` still ahead (or unreadable);
- an alert naming DataDome;
- a request in the last 2 hours whose note names DataDome;
- an IP hold.

If that snapshot can't be read, the run doesn't start (exit 1).

**Runs are pinned to one host.** The hourly limit, the lock and the DataDome hold marker live on
the machine that runs the script (`~/.local/state/hearth/brain-e2e`). A second machine knows
nothing of them. Run the live E2E from one host only (the owner's Mac), never from winbox, CI or a
second Mac as well. The fake-HA tests are the exception: they never reach a real HA, so they run
anywhere.

Production is unreachable from the script by construction. The instance is a constant, and
`--instance` or `BRAIN_E2E_INSTANCE` naming anything but `sandbox` is refused (exit 64). Before the
first check, the sandbox's own `GET …/sandbox/admin/brain` must answer `role: "sandbox"` (else
exit 65). Production is only ever read, through two constant GETs: `…/production/admin/brain`,
before and after the run (check 11; on 0.2.x the legacy snapshot's sign-in counts stand in), and
`…/production/snapshot` (the hold guard above).

## Running the live E2E

Set up once:

| What | Where |
|---|---|
| HA token | Keychain `hearth-ha-token`, account `claude` (or `HEARTH_HA_TOKEN`) |
| Test account email, only grepped for in the sandbox log | Keychain `hearth-cp-test-email`, account `claude` (or `BRAIN_E2E_TEST_EMAIL`) |
| HA base URL | `HEARTH_HA_URL=https://<your HA host>` |
| Test location | `BRAIN_E2E_LAT`, `BRAIN_E2E_LON`: a point the saved sandbox location is near |

Keep the URL, the email and the coordinates out of the repository (it is public). A missing test
email refuses the run before any traffic (exit 78), because check 10 could never pass without it.

The Supervisor info is read over HA's websocket, which needs `aiohttp`. The script runs Python
with `-I` (isolated), which ignores user site-packages (`pip install --user`). Homebrew's Python
also refuses a plain `pip install` (PEP 668). So install it in the venv the script looks for
first:

```bash
python3 -m venv ~/.local/share/hearth/brain-e2e-venv
~/.local/share/hearth/brain-e2e-venv/bin/pip install aiohttp
```

Without that venv the script uses `python3` and refuses (exit 78) if it can't import `aiohttp`.

Prerequisites on the sandbox (`/dashboard/brain-sandbox`): one account, "Test" (`test: true`),
active, with the test password saved and the test location picked. Watch-only is on, Auto is off,
and the account is not in line.

```bash
scripts/brain-e2e.sh                  # run the 11 checks
scripts/brain-e2e.sh --write-record   # and, when all pass, write ha/releases/<version>.json
```

The checks, in order (a failure skips the rest except 10 and 11):

1. health and version: the brain, the Supervisor info and GHCR's digest for the tag agree;
2. the sandbox holds exactly one account, and it is `test`;
3. isolation: a random install gets 409 `not-bound`;
4. sign-in state (one "Sign in now" only if signed out);
5. `checkPlugs`, then the site's station details (0.3.9): reading the stations list asks the brain
   for them. Within the wait at least one charger is read (`sharedRead`, `sharedCheckedAt`), and
   every station carries `shared` and `autoExcluded`. At most one anonymous ChargePoint call per
   30 s, and none for a site read within the week;
6. location search, including the saved location;
7. settings round trip (accept mode there and back, the location set again);
8. join and Auto: watch-only off (confirmed), join, watch-only on, Auto on (in line), Auto off;
9. leave and clean: watch-only off (confirmed), leave, watch-only on, and the run ends (else
   ATTENTION).
   - From brain 0.3.42 (`capabilities.leaveTarget`) the leave names the snapshot's own `target`
     (QA-183).
   - If that leave is refused, or doesn't end for any reason, a plain leave follows at once and the
     check fails. The snapshot naming no target fails it too;
10. no test email, HA token or probe install id in the sandbox add-on log;
11. production untouched: no production sign-in during the run.
    - It fails when production's sign-ins today (logins + failed) rose, or its rolling
      `signInsThisHour` rose.
    - The hourly count may fall, when an old sign-in leaves the hour.
    - A run across production's midnight fails safe: run it again.

Exit codes: 0 passed, 1 a check failed, 64 refused argument or instance, 65 not the sandbox, 69
DataDome hold, 75 rate limit, hold or another run, 78 configuration.

**A stale lock.** One run at a time holds `~/.local/state/hearth/brain-e2e/lock`. If a run was
killed (`kill -9`, a crash, a closed terminal) the lock stays, and every later run refuses with
"another brain-e2e run holds …/lock" (exit 75). First make sure no run is still going
(`pgrep -fl brain-e2e.sh` prints nothing). Then remove the lock with
`rmdir ~/.local/state/hearth/brain-e2e/lock`. A killed run may also have left the test account
changed, so check `/dashboard/brain-sandbox` (watch-only ON, Auto off, not in line). Never remove
`hold-until` this way.

`--write-record` writes the pass record only when all 11 checks passed and the account was put back.
It never overwrites one. The `imageDigest` is read from GHCR exactly as `scripts/brain-promote.sh`
reads it, so the promotion gate accepts it. Commit the record, then promote
(`ha/releases/README.md`).

## The Simulator on the sandbox

Debug, Simulator and UI-test builds use the `sandbox` instance. Release builds use `production`,
and there is no in-app switch.

To bind the Simulator's install to the sandbox test account:

1. On `/dashboard/brain-sandbox`, check the Test account's linked phone. If an old Simulator or a
   device is linked, **Unlink** it first, because a bound account can't be re-linked. Erasing a
   Simulator gives it a new install id, so it needs a new link.
2. In the Simulator app: Settings → ChargePoint (brain mode) → **Set up ChargePoint on Hearth
   Brain** → **pick** the unbound "Test" account. Don't create a new one: the sandbox holds at most
   one.
3. Confirm the dashboard shows the Simulator's model as the Test account's phone.

Never sign the Simulator in to a ChargePoint account. The test account's password lives only in the
sandbox brain.

## Testing the script itself

```bash
scripts/brain-e2e/test/run-tests.sh
```

This runs `brain-e2e.sh` against a fake Home Assistant (`scripts/brain-e2e/test/fake_ha.py`, on
127.0.0.1, with a fake GHCR). It never reaches a real HA, brain or ChargePoint.

The script's test mode is on only when three things hold, and a real Home Assistant can't meet them,
not even a loopback SSH tunnel to one:

1. `HEARTH_HA_URL` is plain http on loopback.
2. `BRAIN_E2E_FAKE_NONCE` holds the nonce the tests generate for that run.
3. A tokenless `GET /_fake/state` echoes that nonce. A real HA answers 404 or 401.

Only in test mode are the overrides `BRAIN_E2E_STATE_DIR`, `BRAIN_E2E_RELEASES_DIR` and
`BRAIN_E2E_REGISTRY_URL` honoured, and polling under 1 s or waiting under 60 s allowed. Anything
else gets every real-mode guard: the overrides are refused (exit 78), the Keychain supplies the
secrets the env doesn't, and the hourly limit and the hold marker live in
`~/.local/state/hearth/brain-e2e`.

No proxy is ever used. The script unsets every `*_proxy` variable, gives every curl
`--noproxy '*'`, and runs aiohttp with `trust_env` off, so the HA token goes only to
`HEARTH_HA_URL`.

The tests prove that
the script:

- refuses production, a non-sandbox role, the test-only overrides against a real HA and a missing
  test email;
- sends exactly one "Sign in now" when signed out, and none when the credentials are missing or the
  sign-in is rejected, capped or blocked;
- never sends the HA token to a websocket that redirected, or through a proxy;
- gives a loopback server that isn't the fake every real-mode guard;
- stops (69) on a production sign-in hold or DataDome block, at the start or mid-run, and passes
  over an expired hold or an old DataDome note;
- reads a 0.2.16 production (no admin/brain) through its legacy snapshot alone;
- waits for a join still running at a failure and leaves the place it took, or raises ATTENTION
  when no place appears;
- fails on a leaked email, a production sign-in, a bound probe or an add-on info with no image;
- stops on DataDome holds;
- enforces the hourly limit;
- restores watch-only after a failure;
- reports a leave whose target is wrong, out of date or not taken, after leaving with a plain one;
- writes a valid record that `scripts/brain-promote.sh --check` accepts.

The tests also run shellcheck. They need `python3` with `aiohttp`, `jq`, `curl` and `shellcheck`.
