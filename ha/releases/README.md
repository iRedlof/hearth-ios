# Hearth Brain pass records

Production (`ha/hearth_brain`) runs only a version that has passed the live end-to-end checks on
the sandbox (`ha/hearth_brain_sandbox`). Each file here, `<version>.json`, is the proof for one
version.

## The release flow

1. A change bumps `BrainVersion.current` and the **sandbox** `config.yaml` together (CI checks they
   match). Merged to `main`, CI publishes `ghcr.io/iredlof/hearth-brain-amd64:<version>`. There is
   one image: production and the sandbox pull the same one.
2. Deploy from `main` with `ha/deploy.sh` (see "Deploying" below), update the sandbox add-on in
   Home Assistant, then run `scripts/brain-e2e.sh --write-record` against it (see "Running the
   E2E"). When every check passes, it writes `ha/releases/<version>.json`. Commit that file.
   When Auto and the leave that names its target don't fit into one place in line, do the trial in two
   parts instead: `--part a`, then `--part b` (see "A trial in two parts").
3. `scripts/brain-promote.sh <version>` checks the record and GHCR, changes only production's
   `version:` and commits `chore(brain): promote <version> to production`. It refuses a record
   that is not committed, or that has uncommitted changes: the promote commit sits on top of the
   exact record it relied on. Push it and open a PR.
4. After the merge, deploy from `main` again. **Take a full Home Assistant backup right before you
   update production** (Settings > System > Backups > Backup now). `brain-promote.sh` prints this
   reminder. That backup is the only way back (see "Rolling back").
5. Update Hearth Brain in Home Assistant.

Production's `version:` changes in no other way. Editing it by hand only makes CI fail. The one
exception is a rollback to the pre-gate version (see "Rolling back").

## The record

```json
{
  "version": "0.3.0",
  "imageDigest": "sha256:<64 hex>",
  "sandboxE2E": "passed",
  "runAt": "2026-12-11T09:30:00Z",
  "runner": "brain-e2e.sh",
  "checks": [
    { "name": "health-version", "result": "passed" },
    { "name": "account-is-test", "result": "passed" },
    { "name": "isolation-not-bound", "result": "passed" },
    { "name": "sign-in-state", "result": "passed" },
    { "name": "check-plugs", "result": "passed" },
    { "name": "location-search", "result": "passed" },
    { "name": "settings-round-trip", "result": "passed" },
    { "name": "join-and-auto-on-off", "result": "passed" },
    { "name": "leave-and-clean", "result": "passed" },
    { "name": "no-secrets-in-log", "result": "passed" },
    { "name": "production-untouched", "result": "passed" }
  ]
}
```

- `version`: the version the file is named for.
- `imageDigest`: GHCR's manifest digest for that tag, the image the sandbox ran.
- `sandboxE2E`: `"passed"`. A run with any failed check writes no record.
- `runAt`: when the run finished, ISO 8601 with a zone (`Z` or `±hh:mm`).
- `runner`: `"brain-e2e.sh"`.
- `checks`: **exactly** the names in `scripts/brain-e2e.sh`'s `CHECKS`, in that order, each with
  `"result": "passed"`. The gate reads the list from the script itself, so a record made before
  a check was added no longer passes. (`ha/tests/test_brain_promote.py` checks this example
  against the script.)

### A trial in two parts

`scripts/brain-e2e.sh --part a` does everything and leaves plainly. `--part b`, 32 minutes to 24 hours later,
joins and does only the leave that names its target. B writes one record for both, and only when every check
of both passed. If either part failed or was `NOT TESTED`, both run again. In place of `checks` the record has
`scriptCommit` and `parts`, exactly `a` then `b`:

- `version`, `imageDigest`, `sandboxE2E`, `runner`: as above. `runAt`: the end of part B.
- `scriptCommit`: the full commit both parts ran from. It must be in the history of the branch that is
  checked, so merge the pull request it came from with a merge commit (no squash, no rebase).
- each part: `part`, `version`, `imageDigest`, `scriptCommit` (all the same in both), `joinSentAt`
  (UTC, to the millisecond; 0.3.42 has whole seconds, and its first join counts as 999 ms later), `runAt`
  (UTC, to the second), `dataSha256` (of the file the part saved on the machine that ran it), and
  `checks`: exactly `PART_A_CHECKS` or `PART_B_CHECKS` of `scripts/brain-e2e.sh`, in order, all passed.

No other field is allowed. A complete single run and this are the only two records the gate accepts.
`scripts/brain-promote.sh <version>` also refuses when `scripts/brain-e2e.sh` or `scripts/brain-e2e/`
changed since `scriptCommit`.

A record never holds an email, password, token, install id or account id.

## The gate

The CI check `promotion-gate` (`.github/workflows/promotion-gate.yml`) runs
`scripts/brain-promote.sh --check` on every pull request and push to `main`. It has no path
filter, so it reports on every pull request and is a required check on `main`. It fails when:

- production's `image:` differs from the sandbox's (a record vouches only for the sandbox's image);
- production's version has no record here;
- the record is not a complete pass (any field above missing or different, or `checks` not
  exactly the E2E's list in order);
- a two-part record isn't exactly as described above, its joins are less than 32 minutes or more than
  24 hours apart, or its `scriptCommit` isn't in the history (a shallow clone fails too);
- `scripts/brain-e2e.sh` has no readable `CHECKS` list, or the list disagrees with its
  `CHECK_COUNT` (the gate fails closed);
- GHCR has no readable image for that tag (not published, or GHCR can't be reached: the gate
  fails closed);
- GHCR's digest for the tag differs from the record's `imageDigest` (the image was replaced
  after the sandbox run).

**The one exception:** `0.2.16`, the version production runs from before this gate existed, is
allowed without a record (`PRE_GATE_VERSION` in `scripts/brain-promote.sh`). No version can be
promoted to it, because a promotion must move to a newer version. Only a rollback goes back to it.

## Deploying

`ha/deploy.sh` copies both add-ons and the integration to Home Assistant. Before it copies
anything, it refuses unless:

- the working tree is clean;
- HEAD is `origin/main`, after a fetch;
- `scripts/brain-promote.sh --check` passes;
- GHCR has the tag for the sandbox's version (`scripts/brain-promote.sh --sandbox-published`).
  This catches a deploy started before the publish job finished.

In both modes it also refuses unless each config.yaml keeps its identity: production
`slug: hearth_brain` with `HEARTH_BRAIN_ROLE: production`, the sandbox `slug: hearth_brain_sandbox`
with `HEARTH_BRAIN_ROLE: sandbox`.

**Bump the version for any behaviour change.** A content change to production's config.yaml at the
same version (for example an option, a schema or a backup exclude) is deployed without a record:
the gate checks only the version and its image. So any change that alters behaviour must come
with a new version, which then needs a sandbox pass record like every other. For now this rule is
a convention, not a check.

`ha/deploy.sh --sandbox-only` copies only the sandbox add-on folder: never production, never the
integration. It skips the first three checks, which guard production, and still needs the
published tag. Use it to refresh the sandbox add-on from a branch.

## Rolling back

There is no downgrade path that keeps your data. Roll back like this:

1. **Restore the backup you took right before the update.** In Settings > System > Backups, open
   it and restore the Hearth Brain add-on. That brings back the previous version and its `/data`.
2. **Set production's version back to `0.2.16`.** Edit `version:` in `ha/hearth_brain/config.yaml`
   by hand (`brain-promote.sh` only moves forward), commit
   `chore(brain): roll production back to 0.2.16` and open a PR. The gate allows `0.2.16` without a
   record. After the merge, run `ha/deploy.sh`, so the add-on store no longer offers the newer
   version as an update.
3. **Enter the ChargePoint password again** on the Hearth Brain page. Backups never hold it. Wait
   an hour after the restore first: the restored sign-in history can under-count recent sign-ins.
4. **Re-register the phone.** Set the APNs key again, then open Hearth on the iPhone so it
   registers its push address. Backups don't hold push tokens or the APNs key either.

The integration can stay at 0.3: it works with production 0.2.16.

**Why a plain downgrade (only setting the version back) isn't enough.** The first 0.3 boot
migrates `/data` in place:

- it moves the 0.2 files into `legacy-0.2/`: the sign-in history, the device id, the settings,
  the run and the history;
- it deletes `credentials.json`, `session.json` and `push-tokens.json`;
- it writes `accounts.json`, `gate.json` and per-account folders.

0.2.16 reads only the 0.2 files at the root of `/data`. Started on migrated data, it finds no
password, no session and no push tokens. It would also:

- make a new device id, so ChargePoint sees a new device;
- start with no sign-in history, so the 5-per-hour guard and any DataDome hold are forgotten;
- fall back to the default settings.

It can't read a 0.3 account's sealed password either. Only the backup from before the update has
the 0.2 files as 0.2.16 left them.

## Running the E2E

- **Run `scripts/brain-e2e.sh` from one machine only.** Its run ledger (the hourly limit) and its
  DataDome hold marker live on the machine that ran it, in `~/.local/state/hearth/brain-e2e`. A
  second machine starts with neither, so between them they could exceed the hourly limit or run
  during a hold.
- **The test email can be recorded on production by mistake.** While production is still on
  0.2.16, the old app saves its credentials through production's legacy route. Integration 0.3
  then records the test email's fingerprint against production. The sandbox's save of the same
  test account is refused with 409 `account-in-other-instance`. The fix: forget it on production
  first, with `DELETE /api/hearth_brain/credentials` (production's legacy credentials route;
  success drops the fingerprint), then save the test account on the sandbox. This also signs
  production out of the test account, which is intended: the test account leaves production.
