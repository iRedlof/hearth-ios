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
   - **No join when Home Assistant is slow.** Three snapshots are timed right before the join. If one
     takes over 1 s, or fails, the script doesn't join and the step fails.
   - **The plain leave is sent by 17 s after the join.** The slowest live leave took 5.9 s, so it then
     ends before 30 s. Whatever runs before it stops earlier, by what is left to do at the slowest
     pace seen since just before the join: the role check, and Auto off or watch-only off when needed.
   - The time is checked before every call, and an offer (`ACCEPT_PENDING` in the place, the run or
     the target) in every snapshot. Either one prints `LEAVING NOW`, fails the run and leaves. In line
     the snapshot is read about every 0.2 s; these are brain GETs, not ChargePoint calls. A step that
     fails in line leaves at once too, before checks 10 and 11.
   - Check 9's leave names the snapshot's target (0.3.42), if at least 5 s are left before the 17 s.
     When it is refused, or hasn't ended in time, the plain leave follows and the check fails. When
     there was no time to find out, it says `NOT TESTED`: neither a pass nor a fault of the brain.
   - **What the plain leave waits for:** the sandbox's own role, right before it (a role that is
     wrong or can't be read stops the leave), and Auto off if Auto was on. Production is not read:
     its answer couldn't change anything. A snapshot that doesn't answer doesn't stop it. A join still
     running isn't waited for: the leave waits behind it in the brain's queue. The account is the one
     check 2 found, the sandbox's only one and marked test. Each call gets 2 s.
   - That leave, and the watch-only off it needs, goes **even during a DataDome hold**. A held
     public charger outweighs one more ChargePoint call, and the brain's own gate still decides.
   - **A join that failed, was dropped or went unanswered is left too.** ChargePoint may have taken it and
     its reply was lost, or the brain restarted. The snapshot can't rule that out; the leave can, because the
     brain reads the line at ChargePoint first. The script then says `ATTENTION`: run
     `scripts/brain-leave-now.sh` a minute later, and it must say `OUT OF LINE`.
   - A leave counts only when it finished, or failed with the brain's exact "Not in line", and the
     snapshot then shows no place, up to 5 s after it ended. A leave that failed for any other reason
     proves nothing, even with no place showing. Otherwise the clean-up leaves again, at most twice.
   - The script can only see an offer the brain has read. The brain re-reads a run's line every
     60 s in the sandbox, so the 17 s limit is the real protection.
   - **Not guaranteed.** The tests end every case below within 30 s of the join, at 20 ms, 150 ms and
     1 s per call and a 5.9 s leave. These can take longer, and the script then says `ATTENTION` if the
     place isn't seen gone:
     - Home Assistant or the brain doesn't answer at all, or its role can't be read: no leave can be
       sent;
     - calls that become slower than 1 s after the join (each can make the leave up to 1 s later);
     - Auto doesn't turn off;
     - ChargePoint takes longer than 5.9 s, or confirms a leave without doing it. The second leave then
       only goes when the place still shows 5 s after the first one ended;
     - a leave that names its target hangs at ChargePoint: the brain runs one command at a time, so the plain
       leave waits behind it. The fake doesn't hold the plain one back, so 30 s isn't proven for this;
     - "Not in line" is also the brain's answer when ChargePoint reports a state the brain doesn't know, or
       a car charging. The scripts can't tell: a refused leave leaves no trace of the state it read. No
       place must show either, the test account never charges, and `brain-leave-now.sh` asks for one
       look in the ChargePoint app (QA-268);
     - the script is killed: see "A killed run" under "Running the live E2E".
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

**Only on a quiet Mac.** The script refuses (75), before any call and without counting the run, at a load of 10 or
more, while a build lock in `/tmp/hearth-locks` is held, or while `RECORDED` is there. It looks once, at the start,
so whoever runs a trial holds the build locks until it ends. Hold them in a second terminal with
`python3 scripts/brain-e2e/hold-mac.py` (Ctrl-C lets go); name any other lock to hold too, such as `sim-03`.
Those locks don't refuse the trial: their `.who` files say `trial <process>`, which counts only while that
process is alive and has the lock open.
`scripts/brain-leave-now.sh` never looks: a place is left whatever else runs.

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
   - If that leave is refused, or hasn't ended in time, a plain leave follows and the check fails. The
     snapshot naming no target fails it too, and so does being too late to try one;
10. no test email, HA token or probe install id in the sandbox add-on log;
11. production untouched: no production sign-in during the run.
    - It fails when production's sign-ins today (logins + failed) rose, or its rolling
      `signInsThisHour` rose.
    - The hourly count may fall, when an old sign-in leaves the hour.
    - A run across production's midnight fails safe: run it again.

Exit codes: 0 passed, 1 a check failed, 64 refused argument or instance, 65 not the sandbox, 69
DataDome hold, 75 rate limit, hold, a busy Mac or another run, 78 configuration.

**A killed run.** Nothing is left to leave the line when the script is killed (`kill -9`, a dead Mac).
So watch a live run from the join to "pass  leave-and-clean", with a second terminal ready. If the
output stops for 10 s while in line, or the window dies, run:

```bash
scripts/brain-leave-now.sh   # HEARTH_HA_URL set as for the run
```

It turns Auto off and watch-only off, sends a plain leave (at most 3), and turns watch-only on again.
It says `OUT OF LINE` only when its own leave proves it and two snapshots 3 s apart show no place, with
no join or leave still running. A leave proves it when it finished, or when it failed with the brain's exact
"Not in line", which it says only after reading the line at ChargePoint. After any other failure (such as
"Couldn't check ChargePoint first") it tries again 30 s later. After 3 such leaves it says `STILL UNKNOWN`:
look in the ChargePoint app, wait 2 minutes, and run it again until it says `OUT OF LINE`. Anything
else is `NOT CONFIRMED`, with what to do next. If its leave is
still running it leaves watch-only off, because turning it on would stop that leave. If the Mac itself
is dead, leave on `/dashboard/brain-sandbox` or in the ChargePoint app, signed in as the test account.

**A stale lock.** One run at a time holds `~/.local/state/hearth/brain-e2e/lock`. If a run was
killed (`kill -9`, a crash, a closed terminal) the lock stays, and every later run refuses with
"another brain-e2e run holds …/lock" (exit 75). First make sure no run is still going
(`pgrep -fl brain-e2e.sh` prints nothing). Then remove the lock with
`rmdir ~/.local/state/hearth/brain-e2e/lock`. A killed run may also have left the test account
changed, so check `/dashboard/brain-sandbox` (watch-only ON, Auto off, not in line). Never remove
`hold-until` this way.

### A trial in two parts

The sandbox makes one ChargePoint call per 3 s, and a run starts with a read of the profile once the place
shows. So one place in line, left by 17 s, can be too short for Auto on and off **and** the leave that names
its target. The full run then ends as `NOT TESTED`. The same trial can be done in two parts:

```bash
scripts/brain-e2e.sh --part a   # everything, and a plain leave
scripts/brain-e2e.sh --part b   # 32 min to 24 h later: a join and only the leave that names its target
```

- Both parts run from the same commit (a worktree with any change is refused), on the same version and image.
  Each counts as a run and keeps every guard and limit above.
- B directly follows an A that passed, and an A is good for one B. If either part fails, is `NOT TESTED` or is
  cut short, **both run again**.
- Between B's join and its leave there is no Auto and no other step. B waits until the place **and** its target
  show: the brain shows the place first when it still has to read the site's plugs.
- Each part saves its results, and the ChargePoint calls its commands made, in
  `~/.local/state/hearth/brain-e2e/parts`: no ids, tokens or addresses. B writes the record when every check of
  both passed. The record holds the SHA-256 of both files.

**A named leave that ends after the plain one was sent.** It can end at about 16 s, when the plain leave is due;
the plain leave is then sent all the same. The step passes only if the brain's timeline shows that ChargePoint
answered the named leave's own call with 200, and that every call of the plain leave went out at least 500 ms
after that answer. "Not in line" from the plain leave alone proves nothing. Calls that overlap, or lines that
are missing: `NOT TESTED`. The full run judges it the same way.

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
- is out of line within 30 s of the join with the real limits, at 20 ms, 150 ms and 1 s per call,
  except in the cases listed as not guaranteed under rule 6;
- doesn't join when a call takes over 1 s;
- writes a valid record that `scripts/brain-promote.sh --check` accepts.

The tests also run shellcheck. They need `python3` with `aiohttp`, `jq`, `curl` and `shellcheck`.
