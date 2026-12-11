# Hearth Brain (sandbox)

This is a second copy of Hearth Brain, for testing. It runs the same image as the **Hearth Brain**
add-on, but it holds only the **test** ChargePoint account. Every new version runs its live checks
here first; the **Hearth Brain** add-on (production) gets that version only after they pass.

Don't sign in to your own ChargePoint account here. Use the Hearth Brain add-on for that.

## How it differs from Hearth Brain

The role is set by the add-on itself (`HEARTH_BRAIN_ROLE: sandbox`), not by any option you can
change. If the role were ever missing, the brain would still run as the sandbox.

The sandbox's limits are built in, so this add-on has no read-rate options:

- At most one account, and it is always the test account.
- No background or idle reads: outside a test run, the sandbox reads ChargePoint only when you
  ask (checking the plugs, or searching for a location), with the usual cooldown. In a run: one
  read a minute while in line, every 10 seconds near a deadline, and never more than one call
  every 3 seconds.
- At most 3 sign-ins in any hour and 6 a day, and never a background re-sign-in outside a run.
- Auto switches itself off after 45 minutes, and a run ends after 3 hours.
- While production reports a ChargePoint (DataDome) block, the sandbox makes no ChargePoint call.

You can't have one ChargePoint account in both add-ons: Home Assistant refuses to save it in the
second one.

## Install it (as a local add-on)

1. Run `ha/deploy.sh` from the Hearth repository (with the add-on share and the `config` share
   mounted). It copies both add-ons, `hearth_brain` and `hearth_brain_sandbox`, and the
   integration. By hand, the `hearth_brain_sandbox` folder needs `config.yaml`, `DOCS.md` and
   `icon.png`.
2. In Home Assistant, go to **Settings > Add-ons > Add-on Store**, open the **⋮** menu and choose
   **Check for updates**.
3. **Hearth Brain (sandbox)** shows under **Local add-ons**. Install and start it.
4. Under **Settings > Devices & services**, confirm the second discovered Hearth Brain (the one
   whose slug ends in `hearth_brain_sandbox`).
5. On the dashboard's **Brain (sandbox)** page, add the account "Test" and sign in with the test
   ChargePoint account.

The log shows the same start-up lines as Hearth Brain (see its documentation), with the role
`sandbox`.

## Options

- **time_zone**: the time zone for daily counts and the history (default `America/Los_Angeles`).
- **retention_days**: how many days of history to keep (1 to 3650, default 90).
- **log_level**: `debug`, `info`, `warning` or `error` (default `info`).

## Backups

The same files as Hearth Brain stay out of backups: the master key, every account's sealed
password, data key, session, push tokens and database, the shared secret and the APNs key. A
restored sandbox needs the test password entered again.

## Releases

A version reaches production only through a pass record, `ha/releases/<version>.json`, which the
live checks (`scripts/brain-e2e.sh --write-record`) write after they all pass here. CI refuses a
production version without one, or whose image differs from the one published.
`scripts/brain-promote.sh <version>` then moves production to that version. See
`ha/releases/README.md`.
