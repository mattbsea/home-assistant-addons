# Plex Media Server (TV tuner)

The community [Plex Media Server app](https://github.com/hassio-addons/app-plex) (v4.1.3, MIT,
by Franck Nijhof and contributors) plus pass-through of a USB DVB TV tuner. Options, ports, folders
and behaviour are identical to upstream; the only difference is the device list in `config.yaml`:
`/dev/dvb/adapter{0,1}/{frontend0,demux0,dvr0,net0}` in addition to `/dev/dri*` and `/dev/vchiq`.
The app runs the unmodified upstream image `ghcr.io/hassio-addons/plex/{arch}:<version>`.

Why a separate app: an app's `devices` list is fixed by its `config.yaml`, so the upstream Plex
app cannot be given the tuner from the Home Assistant UI.

## Installation (new library)

1. Install **Plex Media Server (TV tuner)** from this repository.
2. Get a claim token at <https://www.plex.tv/claim> and put it in the `claim_code` option.
3. Start the app, check the log, open the web UI (port 32400) and finish the Plex setup.
   Use `/media` and `/share` as the base directories for libraries.

If you already run the upstream Plex app, follow *Migrating from the upstream Plex app* instead
(the claim code is then not needed).

## Options

Same as upstream: `log_level` (default `info`) and `claim_code` (only used on the first run of a
fresh data directory, or to re-claim the server). Restart the app after changing them.

## Tuner setup in Plex

Requirements: a Plex Pass (Live TV & DVR needs one), an antenna or cable feed, and the tuner
plugged in so the host has `/dev/dvb/adapter0` and `/dev/dvb/adapter1` (the dualHD is two tuners).

1. Start the app (restart it if you plugged the tuner in after it started).
2. In Plex open **Settings > Live TV & DVR > Set up Plex DVR**.
3. Plex should list the tuner (both halves of the dualHD). Select it, pick your country and
   postal code, and let Plex scan channels.
4. Confirm the channel list and programme guide, and finish. Set the recording location in
   **Settings > Live TV & DVR > DVR Settings** to a folder under `/media` or `/share`.

If no tuner is found, check that both nodes exist on the host
(`ls -l /dev/dvb/adapter*/` from the host shell) and look in the app log. The app starts fine
without the tuner: Supervisor ignores listed device paths that do not exist.

Access: the upstream services run Plex as root inside the container and Supervisor allows the
listed devices, so no extra group (`video`, gid 28) handling or `video: true` is needed.

## Migrating from the upstream Plex app

The new app has its own `/data`, so it starts as a blank Plex server. To keep your libraries,
watch state, users and settings, copy the old app's data into the new app's data before the new
app's first start. Both apps would also use the same ports and the same Plex server identity, so
they must never run at the same time. This is a copy, never a move: the old app and its data stay
untouched for rollback.

Data directories on the HAOS host (slug = repository hash + app slug):

| App | Data directory |
| --- | --- |
| Upstream Plex (rollback copy) | `/mnt/data/supervisor/addons/data/a0d7b954_plex` |
| This app | `/mnt/data/supervisor/addons/data/a44b0313_plex_dvb` |

The hashes shown are the usual ones for the community repository and for this repository.
Confirm them first (step 2) and use what you actually see. Supervisor creates the new directory
when the new app is installed.

Why a Home Assistant backup does not do this: backups are tied to the app slug and cannot be
restored into a different app. The app's backups also exclude `Metadata` and `Media`
(see `backup_exclude`), so they are not a full copy of the library either.

### Procedure

1. **Install, do not start.** Install **Plex Media Server (TV tuner)** from this repository.
   Leave it stopped. Do not set `claim_code` (an existing `Preferences.xml` carries the server's
   identity and Plex sign-in).
2. **Open a host shell.** Either:
   - **Advanced SSH & Web Terminal** app with **Protection mode** turned off (Info tab). It has
     the `docker` CLI, which can reach the host data partition (used below), or
   - the HAOS developer SSH on host port 22222 (root, see
     <https://developers.home-assistant.io/docs/operating-system/debugging/>), where
     `/mnt/data/supervisor/addons/data` is directly accessible.

   Then check what exists. Run this from the host shell (developer SSH):

   ```bash
   ls -d /mnt/data/supervisor/addons/data/*plex*
   du -sh /mnt/data/supervisor/addons/data/*_plex
   df -h /mnt/data
   ```

   From the Advanced SSH app use the same commands through a helper container:

   ```bash
   docker run --rm -v /mnt/data/supervisor/addons/data:/d:ro alpine sh -c 'ls -d /d/*plex*; du -sh /d/*_plex'
   docker run --rm -v /mnt/data:/m:ro alpine df -h /m
   ```

   Make sure `/mnt/data` has free space for a second copy of the old directory.
3. **Stop the upstream Plex app** (Settings > Apps > Plex Media Server > Stop; do not
   uninstall). Wait until it shows as stopped. Also switch off its **Start on boot** and
   **Watchdog** so a reboot or watchdog cannot start it next to the new one.
4. **Take a safety backup** (optional but cheap): Settings > System > Backups, a partial
   backup of the old Plex app.
5. **Copy the data, preserving ownership, permissions and timestamps** (`-a`). Replace the two
   directory names with what you confirmed in step 2. Developer SSH:

   ```bash
   SRC=/mnt/data/supervisor/addons/data/a0d7b954_plex
   DST=/mnt/data/supervisor/addons/data/a44b0313_plex_dvb
   test -d "$SRC/Plex Media Server" && test -d "$DST" || echo "CHECK THE PATHS"
   cp -a "$SRC"/. "$DST"/
   ```

   Advanced SSH app (same copy, run inside a throwaway container; names as above):

   ```bash
   docker run --rm -v /mnt/data/supervisor/addons/data:/d alpine sh -c '
     test -d "/d/a0d7b954_plex/Plex Media Server" && test -d /d/a44b0313_plex_dvb || exit 1
     cp -a /d/a0d7b954_plex/. /d/a44b0313_plex_dvb/'
   ```

   This only reads the old directory. If the new directory already has files from a test start,
   move it aside (`mv "$DST" "$DST.bak"` then recreate the directory with the same owner) rather
   than merging into it.
6. **Compare** the copy against the original (no output means identical):

   ```bash
   diff -rq "$SRC" "$DST" | head
   du -sh "$SRC" "$DST"
   ```
7. **Start the new app.** Open the log: on a copied library you should not see the "First run"
   message or a claim-code error. Open the web UI on port 32400.
8. **Verify:** you are signed in as the server owner, libraries and watch history are intact, a
   movie plays, remote access still works, and the tuner is detected
   (*Tuner setup in Plex* above). Libraries pointing at `/media` and `/share` keep working because
   the new app maps the same folders.
9. **Keep the old app for rollback.** Leave it stopped (with Start on boot off) and its data
   directory untouched for a while. Rollback = stop the new app, start the old one. Only after
   you are happy, uninstall the old app; that deletes its data directory.

Notes:
- The two apps share one Plex server identity after the copy. Never run both; if you must start the
  old app again, stop the new one first. After a rollback, discard the new app's data before
  trying again if the old app was used in the meantime.
- Plex's transcode directory `/share/transcode` is on the shared folder and needs no change.
- Home Assistant mounts the host data partition at different places depending on the shell. If the
  paths above do not exist, locate the real directory with
  `docker inspect addon_a0d7b954_plex --format '{{ range .Mounts }}{{ .Source }} -> {{ .Destination }}{{ println }}{{ end }}'`
  (container names start with `addon_` or `app_` depending on the Supervisor version).

## Keeping up with upstream

`version:` in `config.yaml` is the upstream release and image tag. The workflow
`.github/workflows/plex-dvb-upstream.yml` checks hassio-addons/app-plex weekly (and on demand)
and, when a newer release exists whose images are published, opens a PR bumping `version:` and
the changelog. Review and merge it; Supervisor then offers the update.

Because `image:` is used, a change of our own that needs a Home Assistant update without an
upstream release is not possible unless the app moves to a small Dockerfile that starts
`FROM` the upstream image.
