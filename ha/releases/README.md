# Hearth Brain pass records

Production (`ha/hearth_brain`) runs only a version that has passed the live end-to-end checks on
the sandbox (`ha/hearth_brain_sandbox`). Each file here, `<version>.json`, is the proof for one
version.

## The release flow

1. A change bumps `BrainVersion.current` and the **sandbox** `config.yaml` together (CI checks they
   match). Merged to `main`, CI publishes `ghcr.io/iredlof/hearth-brain-amd64:<version>`. There is
   one image: production and the sandbox pull the same one.
2. Update the sandbox add-on in Home Assistant, then run
   `scripts/brain-e2e.sh --write-record` against it. When every check passes, it writes
   `ha/releases/<version>.json`. Commit that file.
3. `scripts/brain-promote.sh <version>` checks the record and GHCR, changes only production's
   `version:` and commits `chore(brain): promote <version> to production`. It refuses a record
   that is not committed, or that has uncommitted changes: the promote commit sits on top of the
   exact record it relied on. Push it, open a PR,
   and update production in Home Assistant after the merge.

Production's `version:` changes in no other way. Editing it by hand only makes CI fail.

## The record

```json
{
  "version": "0.3.0",
  "imageDigest": "sha256:<64 hex>",
  "sandboxE2E": "passed",
  "runAt": "2026-12-11T09:30:00Z",
  "runner": "brain-e2e.sh",
  "checks": [{ "name": "health", "result": "passed" }]
}
```

- `version`: the version the file is named for.
- `imageDigest`: GHCR's manifest digest for that tag, the image the sandbox ran.
- `sandboxE2E`: `"passed"`. A run with any failed check writes no record.
- `runAt`: when the run finished, ISO 8601 with a zone (`Z` or `±hh:mm`).
- `runner`: `"brain-e2e.sh"`.
- `checks`: one entry per check, each with a non-empty `name` and `"result": "passed"`.

A record never holds an email, password, token, install id or account id.

## The gate

The CI job `promotion-gate` (`.github/workflows/brain.yml`) runs `scripts/brain-promote.sh --check`
on every pull request and push to `main`. It fails when:

- production's `image:` differs from the sandbox's (a record vouches only for the sandbox's image);

- production's version has no record here;
- the record is not a complete pass (any field above missing or different);
- GHCR has no readable image for that tag (not published, or GHCR can't be reached: the gate
  fails closed);
- GHCR's digest for the tag differs from the record's `imageDigest` (the image was replaced
  after the sandbox run).

**The one exception:** `0.2.16`, the version production runs from before this gate existed, is allowed
without a record (`PRE_GATE_VERSION` in `scripts/brain-promote.sh`). No version can be promoted
to it, because a promotion must move to a newer version.
