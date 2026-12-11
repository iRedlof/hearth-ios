# Hearth Brain

Hearth Brain keeps an eye on your ChargePoint waitlist for the Hearth app, from your Home
Assistant, so your phone doesn't have to.

## What it does

It signs in to ChargePoint as you, reads where you are on the waitlist and how your charging is
going, and keeps a history of everything it does.

**Watch-only is on by default.** It stays on after you install or update the add-on. While it's
on, the brain only reads: it doesn't join or leave the waitlist, accept a spot or snooze. Do those
in the ChargePoint app, as you do today.

If you turn **watch-only off** (on the Hearth Brain page, while the brain is signed in), the brain
may then, when you ask it to:
- join or leave the waitlist;
- accept or snooze an offer;
- rejoin after a snooze;
- answer ChargePoint's "still here?" and "done?" questions.

Before each action it re-checks your waitlist, and it never sends the same action twice. It
doesn't stop a charge. Auto (accepting or snoozing for you) isn't available in this version. Turn
watch-only back on at any time to stop it acting.

It has no web page of its own and opens no port on your network. Home Assistant talks to it
inside Home Assistant, and you see it on the **Hearth Brain** page of your Hearth dashboard.

## Install it (as a local add-on)

Before you start:

- **The image must exist and be public.** The ready-made image
  (`ghcr.io/iredlof/hearth-brain-amd64`) is published only after the add-on is merged to `main`
  in the Hearth repository. GitHub makes a new package private: open it under the repository's
  **Packages**, then **Package settings > Change visibility > Public**. Until then, **Install**
  fails with a download error.

1. Copy the add-on into the add-on share of your Home Assistant. Older versions call that
   share `addons`; newer versions call it `local_apps`. From a Mac with both the add-on share
   and the `config` share mounted (Samba share add-on), run `ha/deploy.sh` from the Hearth
   repository: it finds whichever add-on share is mounted, and refuses if neither is. It also
   copies the integration into `config/custom_components/hearth_brain`. By hand, the add-on
   folder `hearth_brain` needs `config.yaml`, `DOCS.md` and `icon.png`.
2. In Home Assistant, go to **Settings > Add-ons > Add-on Store**. Open the **⋮** menu and
   choose **Check for updates**.
3. **Hearth Brain** now shows under **Local add-ons**. Open it and choose **Install**.
   Home Assistant downloads the ready-made image, so nothing is built on your machine.
4. Choose **Start**. Leave **Start on boot** on. Turn on **Watchdog** too, so Home Assistant
   restarts the brain if it ever stops.
5. Restart Home Assistant (**Settings > System > Restart**), so it loads the integration. Then,
   under **Settings > Devices & services**, Hearth Brain shows as discovered, with the add-on's
   name and its Supervisor slug: confirm it.

### Check the log

The add-on's **Log** tab should show, in this order:

- `Hearth Brain 0.2.16 starting (watch-only)`.
- The rights the brain gives up as it starts. Usually no line is shown: the brain dropped every
  special right. On a Home Assistant whose kernel is newer than the image, you see
  `hearth-brain-start: setpriv cannot drop "all" capabilities here; dropping the N it knows`.
  That is fine too: the brain still runs without any special right.
- `Removed 0 left-over temporary file(s) from /data` (a number above 0 only after a crash).
- `Published Supervisor discovery for hearth_brain (host …, port 8099)`: Home Assistant can find
  the brain. `The discovery message was refused` means it can't; restart the add-on.
- `Clock synchronized (…)`, with the rule that confirmed the clock (for example
  `kernel clock error under 16 s`). The brain makes no ChargePoint call before this line. If you
  see `Waiting for the system clock to be NTP-synchronized` for more than a few minutes, check
  the time settings of the Home Assistant host.

## Sign in to ChargePoint

You don't type your ChargePoint email or password into this add-on's settings. Enter them on
the **Hearth Brain** page of your Hearth dashboard. Home Assistant passes them straight to the
brain, which keeps them in its own private storage. Home Assistant doesn't store them.

**Enter the password only over a secure connection**: your Home Assistant's `https://` address,
or the Home Assistant app. Over a plain `http://` address on your network the password travels
unencrypted, and the dashboard warns you.

The brain signs in with them, and signs in again on its own whenever ChargePoint ends the
session. It is careful about it:

- If ChargePoint says the password is wrong, it stops trying until you enter a new one, or
  press **Sign in now** on the Hearth Brain page.
- It never tries more than 5 times in an hour, so it can't get your account locked.
- If ChargePoint's bot check (DataDome) blocks a sign-in, it waits 1 hour before trying again,
  then 2, then 4 hours if it keeps being blocked. **Sign in now** can try once, after half the
  wait.
- If ChargePoint refuses even a brand-new session, actions say so and the brain tries again
  later, instead of signing in over and over.

Your password and email never show up in the log or the history.

## Pushes to your iPhone

During a run, the brain keeps the ChargePoint Live Activity on your iPhone's Lock Screen up to
date, and sends its alerts (your turn, accepted, snoozed, charging complete), even with Hearth
closed. It sends them through Apple's push service, and only to the iPhone that started the run.
A run you start on the Hearth Brain page (or one Auto starts) goes to the iPhone you last used
Hearth's controls on, else to the iPhone that first registered last. Installing Hearth on
another phone doesn't take your pushes; reinstalling it on the same iPhone keeps them there. The
brain forgets an iPhone that hasn't opened Hearth or used its controls for 30 days, but never the
one a run is using, and never the last iPhone left. Your alert settings decide which alerts you
get. As on Android, a few alerts are always sent: an offer or hold that ran out unanswered
("Offer missed", "Hold missed"), and the run ending because ChargePoint no longer has you in
line ("Out of the waitlist", "You lost your place", "Hold ran out"). The run ends once two
readings in a row show you out of line, but not while a hold's plug-in deadline is still ahead
(ChargePoint can be slow to show the session), and a Leave you sent ends it without a note.

It needs your APNs key, the `.p8` file Apple gave you for "Hearth Brain push". **Set it once**,
from a Mac, in a Terminal:

1. In Home Assistant, open your profile, then **Security**, and create a **long-lived access
   token**. It must be for a user on the Hearth Brain allowlist.
2. Run this, with your Home Assistant address and the path to your `.p8` file. `read -s` asks
   for the token without showing it or keeping it in your shell history, and the key goes
   straight to the brain without being shown on screen:

   ```sh
   HA_URL="https://your-home-assistant:8123"
   printf 'Home Assistant token: '; read -rs HA_TOKEN; echo
   jq -n --rawfile key /path/to/AuthKey_F7PS4HT2U3.p8 \
     '{keyId: "F7PS4HT2U3", teamId: "5D7M37QQLU", key: $key}' |
     curl -sS -X PUT "$HA_URL/api/hearth_brain/push_key" \
       -H "Authorization: Bearer $HA_TOKEN" -H "Content-Type: application/json" \
       --data-binary @- -o /dev/null -w '%{http_code}\n'
   ```

   `200` means it was saved. `400` means the file or the IDs are wrong. `403` means the token's
   user is not on the allowlist.
3. The **Log** tab says `APNs key F7PS4HT2U3 saved`.

Then open Hearth on your iPhone once. It registers itself with the brain. The Log says
`Push tokens registered for iPhone (…xxxx)`.

To remove the key, send the same request with `-X DELETE` and no body. The brain then sends
nothing until you set it again.

The brain only pushes while it is running a waitlist for you. Pushes never make it call
ChargePoint. The Hearth Brain page counts the pushes sent and the ones that failed.

## Settings

The add-on's **Configuration** tab has three settings:

| Setting | Default | What it does |
| --- | --- | --- |
| `time_zone` | `America/Los_Angeles` | Your time zone. It decides when a day starts and ends in the daily totals. |
| `retention_days` | `90` | How many days of detailed history to keep, from 1 to 3650. Daily totals are kept forever. |
| `log_level` | `info` | How much goes in the log: `debug`, `info`, `warning` or `error`. |
| `active_read_seconds` | `30` | During a run, how often the brain reads your place in line, from 5 to 300 seconds. |
| `deadline_read_seconds` | `5` | During a run, how often it reads from 3 minutes before an offer's deadline until it passes, from 2 to 60 seconds. |

Restart the add-on after you change a setting.

The Hearth Brain page's Settings card always says "90 days": that is the default. If you change
`retention_days`, the brain uses your value, but the page doesn't show it until a later version.

## Backups

Home Assistant backups include this add-on, but **not** these files:

- `credentials.json`: your ChargePoint email and password;
- `session.json`: the current ChargePoint sign-in;
- `secret`: the add-on's copy of the private key that Home Assistant and the brain share;
- `brain.sqlite`: the history;
- `push-tokens.json`: your iPhone's push addresses;
- `apns-key.json`: your APNs key.

So your password never sits inside a backup file, nor does your APNs key. After you restore a
backup, enter your ChargePoint password on the Hearth Brain page again, set the APNs key again
(see "Pushes to your iPhone") and open Hearth once. The history starts fresh.

The shared key itself is not kept out of every backup: Home Assistant also keeps it in the
Hearth Brain integration's settings, and Home Assistant backups include those. Keep your
backups as private as your Home Assistant. The brain makes a new key when it starts without
one, and sends it to Home Assistant, so a restored old key is replaced.

A few small files **are** kept in backups, on purpose:

- `signin.json` remembers when the brain last tried to sign in. With it, restoring a backup
  doesn't simply forget the 5-tries-an-hour limit.
- `device.json` holds the brain's device ID. With it, ChargePoint keeps seeing the same device
  after a restore, not a new one.
- `settings.json` holds your settings: watch-only, the location, the accept mode and the
  alerts.
- `run.json` holds the run the brain is managing, if there is one.

If `settings.json` is damaged, the brain keeps it as `settings.json.corrupt`, says so once in
the **Log** tab, and goes on watch-only with the default settings until you save them again.
If `run.json` is damaged, it is kept as `run.json.corrupt` and there is no run (Auto is off).
A file the brain can't read, or one written by a newer version of the add-on, is left where it
is; the brain is then watch-only with no run until the file is saved again. Before it saves
over a newer version's file, it keeps that file as `settings.json.newer` (or `run.json.newer`).
If turning watch-only on can't be saved (a full disk), the old `settings.json` is set aside as
`settings.json.unsaved`, so the brain is still watch-only after a restart.

A restored `signin.json` is only as recent as its backup: sign-ins made after that backup are
not in it, so for up to an hour the brain can under-count them. **After a restore, wait an hour
before you enter the password again.**

## Recovery

The brain refuses to start, and the add-on stops at every start, when `device.json` or
`brain.sqlite` under `/data` is damaged. It never replaces them on its own: a new
`device.json` makes ChargePoint see a new device, and `brain.sqlite` is your history. The
**Log** tab names the file in one line:
`The brain could not open /data/<file> (…). If it is damaged: Stop the add-on, delete …`.

To recover:

1. **Stop** the add-on.
2. Delete the file the log names. `/data` is the add-on's private folder, which the Samba
   share doesn't show. Use the **Advanced SSH & Web Terminal** add-on with **Protection mode**
   off, and run (for `brain.sqlite`, also remove `brain.sqlite-wal` and `brain.sqlite-shm`):

   ```sh
   docker run --rm -v /mnt/data/supervisor/addons/data/local_hearth_brain:/data alpine \
     rm -f /data/device.json
   ```

   `local_hearth_brain` is the Supervisor's slug of the local add-on (the confirm step under
   **Devices & services** shows it); use yours if it differs. On Home Assistant OS,
   `/mnt/data/supervisor/addons/data/<slug>` is where the add-on's `/data` lives.
3. **Start** the add-on again. It makes a new file.

Never delete `signin.json`: it holds the sign-in history, so the 5-tries-an-hour limit still
holds after the fix. A damaged `signin.json` is set aside by the brain itself, which then
pauses signing in for an hour.

## Updating, and rolling back

**Take a full Home Assistant backup right before you update this add-on** (Settings > System >
Backups > Backup now). A new version reaches this add-on only after it passed its checks on
Hearth Brain (sandbox), but that backup is still your only way back.

To roll back from 0.3 to 0.2.16:

1. Restore the Hearth Brain add-on from that backup (Settings > System > Backups). This brings back
   the previous version and its data.
2. In the Hearth repository, set `version:` in `ha/hearth_brain/config.yaml` back to `0.2.16`,
   merge it and run `ha/deploy.sh`, so the add-on store stops offering the newer version.
   `ha/releases/README.md` has the details.
3. Wait an hour, then enter your ChargePoint password again on the Hearth Brain page.
4. Set the APNs key again ("Pushes to your iPhone") and open Hearth on your iPhone, so it
   registers again.

**Why not just install the old version over the new one?** The first 0.3 start reorganizes the
add-on's private folder for several accounts. It deletes the old password, sign-in and push files,
and moves the sign-in history, device ID and settings into `legacy-0.2/`. 0.2.16 doesn't look
there. Started on that folder, it would have no password and no push addresses. ChargePoint would
see a new device, the 5-tries-an-hour history would be forgotten, and your settings would go back
to the defaults. Only the backup from before the update has the files the way 0.2.16 left them.

## Privacy and security

- Every file the brain keeps is readable only by the brain.
- The brain runs as its own limited user, not as an administrator. It drops all special rights
  as it starts.
- It talks only to ChargePoint, to your own Home Assistant, and to Apple's push service, for
  pushes to your iPhone.
- Your iPhone's push addresses and your APNs key never appear in the log, the history or a
  backup.
