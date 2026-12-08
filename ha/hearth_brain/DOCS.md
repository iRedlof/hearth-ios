# Hearth Brain

Hearth Brain keeps an eye on your ChargePoint waitlist for the Hearth app, from your Home
Assistant, so your phone doesn't have to.

## What it does

For now it only **watches**. It signs in to ChargePoint as you, reads where you are on the
waitlist and how your charging is going, and keeps a history of what happened.

It never acts for you. It doesn't join or leave the waitlist, accept a spot, snooze, or stop a
charge. Do all of that in the ChargePoint app, as you do today.

It has no web page of its own and opens no port on your network. Home Assistant talks to it
inside Home Assistant, and you see it on the **Hearth Brain** page of your Hearth dashboard.

## Install it (as a local add-on)

1. Copy the `hearth_brain` folder (from `ha/` in the Hearth repository) into the `addons`
   folder of your Home Assistant. Newer versions call that folder `local_apps`. Use the Samba
   share or the Terminal & SSH add-on to do this. The folder needs `config.yaml`, `DOCS.md`
   and `icon.png`.
2. In Home Assistant, go to **Settings > Add-ons > Add-on Store**. Open the **⋮** menu and
   choose **Check for updates**.
3. **Hearth Brain** now shows under **Local add-ons**. Open it and choose **Install**.
   Home Assistant downloads the ready-made image (`ghcr.io/iredlof/hearth-brain-amd64`), so
   nothing is built on your machine.
4. Choose **Start**. Leave **Start on boot** on. Turn on **Watchdog** too, so Home Assistant
   restarts the brain if it ever stops.

The **Log** tab should say `Hearth Brain 0.1.0 starting (watch-only)`.

## Sign in to ChargePoint

You don't type your ChargePoint email or password into this add-on's settings. Enter them on
the **Hearth Brain** page of your Hearth dashboard. Home Assistant passes them straight to the
brain, which keeps them in its own private storage. Home Assistant doesn't store them.

The brain signs in with them, and signs in again on its own whenever ChargePoint ends the
session. It is careful about it:

- If ChargePoint says the password is wrong, it stops trying until you enter a new one, or
  press **Sign in now** on the Hearth Brain page.
- It never tries more than 5 times in an hour, so it can't get your account locked.

Your password and email never show up in the log or the history.

## Settings

The add-on's **Configuration** tab has three settings:

| Setting | Default | What it does |
| --- | --- | --- |
| `time_zone` | `America/Los_Angeles` | Your time zone. It decides when a day starts and ends in the daily totals. |
| `retention_days` | `90` | How many days of detailed history to keep, from 1 to 3650. Daily totals are kept forever. |
| `log_level` | `info` | How much goes in the log: `debug`, `info`, `warning` or `error`. |

Restart the add-on after you change a setting.

## Backups

Home Assistant backups include this add-on, but **not** these files:

- `credentials.json`: your ChargePoint email and password;
- `session.json`: the current ChargePoint sign-in;
- `secret`: the private key that Home Assistant and the brain share;
- `brain.sqlite`: the history.

So your password never sits inside a backup file. After you restore a backup, enter your
ChargePoint password on the Hearth Brain page again. The history starts fresh.

Two small files **are** kept in backups, on purpose:

- `signin.json` remembers when the brain last tried to sign in. With it, restoring a backup
  can't reset the 5-tries-an-hour limit and get your account locked.
- `device.json` holds the brain's device ID. With it, ChargePoint keeps seeing the same device
  after a restore, not a new one.

## Privacy and security

- Every file the brain keeps is readable only by the brain.
- The brain runs as its own limited user, not as an administrator. It drops all special rights
  as it starts.
- It talks only to ChargePoint and to your own Home Assistant.
