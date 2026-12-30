# Changelog

## 1.0.48

### Changed — charger voltage reads 0 while unplugged
- Unplugged, the car's charge port sensor rests at a volt or two and the car sends that. The
  add-on now republishes charger voltage under `<topic_base>/<VIN>/eff/ChargerVoltage` as 0 while
  the charge state is Disconnected, and the Charger voltage sensor reads from there.

## 1.0.47

### Fixed — controls refused with "unknown vehicle" after an add-on restart
- After a restart the add-on only knew the car once it streamed again, so every control, Wake
  included, was refused until then, and a sleeping car never reconnects on its own. Controls now
  also accept a car the MQTT broker still holds retained telemetry for, so Wake works right after
  a restart.

## 1.0.46

### Fixed — seat and steering wheel heaters showed on while climate was off
- The car keeps reporting the last chosen heat level after climate turns off, but the heaters only
  run with climate on. The add-on now republishes an effective level under
  `<topic_base>/<VIN>/eff/<field>` (0 while climate is off), and the seat heater and steering
  wheel heater selects read from there, so they show "off" when nothing is heating.

## 1.0.45

### Fixed — Home Assistant display details
- Numeric sensors now set `suggested_display_precision` by unit (battery 0 decimals, distance 1,
  odometer 0, temperatures 1, tire pressure 1, energy and power 1), so a battery level no longer
  shows as 65.37142857. Home Assistant applies it after converting to your units; you can still
  change it per entity.
- The **Software update** entity read *unknown* when no update was waiting, because the car sends no
  pending version. The add-on now publishes `{installed_version, latest_version}` to
  `<topic_base>/<VIN>/software` from the car's `Version` and `SoftwareUpdateVersion`, with latest equal
  to installed when nothing is waiting, so it shows *up to date*.
- The discovery and command log lines (`[ha-mqtt]`, `[commands]`) are flushed, so they show in the
  add-on log.

## 1.0.44

### Added — Home Assistant entities over MQTT (discovery)
- With the MQTT backend on, the add-on publishes Home Assistant MQTT discovery for every field in the
  requested roster. Home Assistant creates a device **named after the car** (the `VehicleName` the car
  reports, else its Fleet API display name; it waits up to 10 minutes for one, then uses
  "Tesla <last 6 of VIN>"). Renaming the car renames the device. It holds over 100 sensors, binary
  sensors and two GPS device trackers (location and destination), plus **Telemetry connected** from the
  connectivity topic. Sensors read the binary's own topics (`<topic_base>/<VIN>/v/<Field>`); nothing is
  republished.
- Entity IDs are `<car name>_telemetry_<field>` (override with `backends.mqtt.entity_prefix`), so they
  never collide with the Tesla Fleet integration's `<car name>_<field>` IDs.
- Units are the car's own (miles, mph, °C, bar, kWh, kW) with a device class, so Home Assistant shows
  them in your unit system. Enum values lose Tesla's prefix (`DetailedChargeStateCharging` → `Charging`).
  `DoorState` becomes six binary sensors (four doors, frunk, trunk).
- Discovery is re-sent after a broker reconnect and when Home Assistant restarts
  (`homeassistant/status` → `online`). A field removed in the field editor has its entity removed.
  Turning MQTT off leaves the entities in place (unavailable through the add-on's
  `<topic_base>/_addon/status` will message), so a brief toggle loses no history.
- **Keep each field's last value on the broker** (`retained`, on by default) is passed to the binary's
  MQTT config, so entities fill in after a Home Assistant restart.

### Added — controls (the Tesla Fleet integration's commands)
- The same device gets controls that send signed Fleet API commands through the bundled
  `tesla-http-proxy` and the virtual key paired in wizard step 17:
  - buttons: wake up, flash lights, honk horn, keyless driving, play fart, Homelink
  - switches: sentry mode, charge, defrost, auto seat climate left and right, auto steering wheel heater
  - locks: doors, charge cable (unlock only, as with the Fleet integration)
  - covers: windows (vent and close), charge port door, frunk (open only), trunk
  - climate: on/off, temperature, climate keeper (keep, dog, camp)
  - numbers: charge limit, charge current
  - selects: front seat heaters, steering wheel heater
  - update: install the waiting software update
  The Fleet integration's media player has no MQTT equivalent in Home Assistant and is not included.
- A car that is asleep is woken first (wake_up, then up to 45 seconds), as the Fleet integration does.
  Seat and steering wheel heaters start climate first when it is off.
- Each command's outcome goes to `<topic_base>/<VIN>/cmd_result` and the **Last command** sensor, so a
  refusal (asleep, already on, missing scope) shows in Home Assistant.
- The Tesla login now asks for `vehicle_cmds` and `vehicle_charging_cmds`. A login from an earlier
  version lacks them: enable **Vehicle Commands** and **Vehicle Charging Management** for your app on
  developer.tesla.com, then log in again in the wizard's Tesla login step. Until then commands answer
  "not allowed (HTTP 403)"; telemetry is unaffected.
- New fields requested for the controls' state: `SeatHeaterLeft`, `SeatHeaterRight`,
  `AutoSeatClimateLeft`, `AutoSeatClimateRight`, `HvacSteeringWheelHeatLevel`,
  `HvacSteeringWheelHeatAuto`. The roster change re-sends `fleet_telemetry_config` once after the update.
- Wizard (*Backends & tuning*): **Create Home Assistant entities**, **Add controls in Home Assistant**
  and **Keep each field's last value on the broker**, all on by default. Anyone who can publish to your
  MQTT broker can send these commands, so keep the broker's login required (the Mosquitto add-on's
  default).
- The image adds `python3-paho-mqtt`.

## 1.0.43

### Added — self-driving software version and the 2-motor drive-unit fields
- `SelfDrivingSoftwareVersion` (278, string). Upstream added it on 2026-11-03 in commit `bb7c8a9`
  (`protos/vehicle_data.proto`). Shown on the Self-driving tile. It is a string, so it has no
  `minimum_delta`; Tesla already sends a field only when the value changes, and the interval is 300 s
  (same cadence as `SoftwareUpdateVersion`). The proto comment says the field is first available in
  firmware **2026.44.3**. A car on 2026.38.6 may not emit it, and Tesla's API may answer
  `Unknown field SelfDrivingSoftwareVersion`. That field is dropped and the rest of the config still
  goes through. The row stays hidden until a value arrives. On firmware older than 2026.44.3 the
  dashboard lists the field under **Not yet supported by Tesla**. That is expected, not a fault.
- Drive-unit fields for a 2-motor car (Model Y front + rear), checked against
  `protos/vehicle_data.proto` on upstream `main`. There is no `DiStatorTempR` in the 135-167 block:
  the rear stator, heatsink and motor current are the original enum entries. Requested:
  `DiStatorTempF` (149), `DiStatorTempR` (18), `DiHeatsinkTF` (138), `DiHeatsinkTR` (15),
  `DiInverterTF` (165), `DiInverterTR` (164), `DiMotorCurrentF` (155), `DiMotorCurrentR` (20),
  `DiTorqueActualF` (146), `DiTorqueActualR` (145). Not requested: every `REL` / `RER` name
  (rear-left / rear-right, the extra corners on a 3-motor car such as Cybertruck).
- Sampling stays small. Temps and current: 60 s, `minimum_delta` 1, resend 600 s. Torque: 30 s
  (the modest end of 10-30 s, because it moves while driving), `minimum_delta` 5 Nm, resend 600 s.
  Tesla transmits on change, so a parked car stays quiet apart from the heartbeat.
- Dashboard **Drive units** tile: stator, heatsink and inverter temperatures (the car reports °C;
  the existing °C/°F toggle converts them), motor current (A), axle torque (Nm).
- None of these are in `ESSENTIAL_FIELDS`, so an `Unknown field` answer can drop them and cannot
  drop the fields TeslaMate needs. The unknown-field budget in one send is 20 (it was 10). That
  covers every non-essential field this roster added after enum 260 (15 names: 260-268, 272-276,
  and 278). Drive-unit fields use older enum numbers (15-165), so they are outside that count.

### Changed — fleet-telemetry binary pinned to upstream commit 6689adb
- v0.9.5 (2026-09-28) still has no Field enum entry past 271, and the logger names fields via
  `protos.Field_name`. Field 278 is named only in a binary built at or after `bb7c8a9`. Pinned to
  `6689adb831691b1de211b4aa8220babf7309f31c` ("Add SemiCruiseActive field", 2026-11-24), which is
  after `bb7c8a9` and still builds with Go 1.27.0, libsodium 1.0.19 and libzmq 4.3.4 — the recipe
  this Dockerfile already uses. The commits after it (2026-11-30) bump Go to 1.27.4 and those two
  libraries, so they were not taken. `SemiCruiseActive` (280) and `SemiTrailerLatched` (279) are
  Semi-only and are not requested. The amd64 image was built on GitHub Actions run
  [48382268761](https://github.com/mattbsea/home-assistant-addons/actions/runs/48382268761)
  (`ubuntu-latest`, `BUILD_FROM=ghcr.io/home-assistant/amd64-base-debian:bookworm`): image
  `sha256:5789c6fb336732da54bf53c90ac9a3c32bfbfddc76eb9251dad50f943a491a61`, 81869280 bytes.
  With no config the binary exits 2 on `error=load_service_config` (it has no `--version` flag).
  The binary contains `SelfDrivingSoftwareVersion` and `SemiCruiseActive`. Switch back to a tagged
  image once a release contains `6689adb`.
- Version: patch bump, following this changelog (1.0.37 and 1.0.38 shipped new fields and a binary
  pin as a patch).

## 1.0.42

### Fixed — a transient zero reading no longer re-anchors "since tracking began"
- A `(0, 0)` counter pair (and any non-finite or negative value) is now treated as "no reading": it
  never seeds the baseline, never re-anchors it, and is skipped by the record-log scan. A single glitch
  frame can no longer wipe the original baseline and make the since-tracking share meaningless.
- A counter drop below the baseline is now a **pending reset candidate**, not an immediate re-anchor.
  The reset is confirmed only after a second consecutive reading is also below the baseline; a reading
  at or above the baseline discards the candidate and keeps the old baseline. While pending, the old
  baseline keeps being used, no negative gain is shown, the tile notes a possible counter reset, and
  `/api/state` carries `since_tracking.reset_pending: true`.
- **Upgrade repair:** a stored baseline with source `reanchor` and `sd_miles == 0` /
  `total_miles == 0` (the glitch signature) is discarded when loaded, so it is rebuilt from the record
  log (or the first live reading). Other stored baselines are untouched. One log line records it.

## 1.0.41

### Fixed — dashboard rows wrapped badly on narrow cards
- Tile rows (`.kv`) are now a two-column grid (`minmax(0,1fr) auto`). A value and its unit sit in one
  non-wrapping, right-aligned cell, so "16,716.3 mi" and "97.07 %" no longer split over two lines and the
  value column lines up on every row. Long labels wrap inside their own column, and the ⓘ marker is joined to
  the label's last word with a no-break space so it can no longer dangle on its own line. Long text values
  (such as "n/a until the car has driven 1 mile") wrap within 12em instead of squeezing the label.
  Markup/CSS only; no data, metric or behaviour change.

## 1.0.40

### Added — self-driving share since tracking began
- The Self-driving tile has a second share, **Self-driving share since tracking began**, measured only
  over the miles driven since the earliest `SelfDrivingMilesSinceReset` / `MilesSinceReset` reading the
  add-on has, so it no longer depends on when the car last reset its counters. Beside it: self-driving
  miles gained, total miles gained and the date tracking began (miles follow the km/mi toggle). The
  existing share is relabelled **Self-driving share (since reset)**.
- **Baseline:** per vehicle, the earliest pair of counters. When none is stored it is looked up in the
  persistent record log (`/data/telemetry-log.jsonl` and its `.gz` rotations, oldest first; the first
  record carrying both counters for that vehicle wins; files are streamed line by line, malformed or
  truncated lines and corrupt archives are skipped, the scan stops at the first match and runs once per
  vehicle per run), else the first live reading is used. Source, timestamp and values are logged once.
  It is stored under `sd_baselines` in `/data/shim-state.json` (by VIN) and survives restarts and updates.
  `IsResend` records never set, move or re-anchor it; a repeated value changes nothing.
- **Share** = self-driving miles gained ÷ total miles gained × 100. The counters move in whole miles, so
  below 1 gained mile the row reads "n/a until the car has driven 1 mile". If gained self-driving exceeds
  gained total, the counters are flagged inconsistent and no share is shown. If either counter drops
  below its baseline (a counter reset) the baseline re-anchors at the new reading, the time and reason
  are kept and a small note appears in the tile; a negative or nonsense share is never shown.
- `/api/state` → `self_driving.since_tracking`: `baseline` `{sd_miles, total_miles, at, source}`,
  `sd_miles_gained`, `total_miles_gained`, `share_pct`, `reason`, `reanchor`. See the data dictionary.
  The TeslaMate-compatible shim output is unchanged (its golden fixture still passes).

### Changed — shares shown to two decimals
- Both self-driving shares are shown to two decimals, rounded half up (a 97 % share reads `97.00`), and
  `share_pct` in `/api/state` now carries two decimals (it had one). Nothing else that exposes a share
  changed: the share is not in the TeslaMate-compatible output.

## 1.0.39

### Fixed — config send no longer fails as a whole on a field Tesla does not know
- 1.0.38's automatic `fleet_telemetry_config` re-send was rejected by Tesla's Fleet API with HTTP 400
  `Unknown field AccessoryRail` (272; the car is on firmware 2026.38.5, below the 2026.38.6 that
  introduces it). Tesla validates the config atomically, so the car kept its previous config and none of
  the new roster took effect, including the valid parts: `RemoteStartActive` (268) and the
  `minimum_delta` for `SelfDrivingMilesSinceReset` / `MilesSinceReset` (259 / 258).
- The send now parses `Unknown field <Name>` (HTTP 400 only; name = letters and digits), drops that
  field and sends again, up to 10 drops per send (one token refresh and one signing proxy for all
  attempts). Every drop is logged, and so are the result (fields sent, fields not supported) and the
  list of fields sent. Any other error (another 400, 401, 403, 5xx, network) drops nothing and keeps
  the old behaviour: inert, retried. The `ESSENTIAL_FIELDS` TeslaMate depends on are never dropped.
- Dropped fields are kept in `shim-state.json` (`telemetry_unsupported`) and shown on the dashboard as
  **Not yet supported by Tesla**, with the firmware note. Their rows stay hidden.
- They are offered again in full once a day and after an add-on update, so they switch on by
  themselves. The roster hash is that of the *desired* roster and is stored after a partial send too,
  so a restart does not re-push the config and the dropped set can't cause a re-send loop. A new
  hourly loop makes the daily retry (and the retry of a failed send) happen without a restart.
- The wizard's "Send to vehicle" uses the same fallback and records the same state.
- Also fixed: a "signing proxy did not start" failure now still persists the rotated refresh token.
- After upgrading, expect one config send at boot (no hash was stored: 1.0.38's send failed).

## 1.0.38

### Added — upstream fields 268 and 272-276 on the roster and dashboard
- Requested from the car: `RemoteStartActive` (268), `AccessoryRail`, `PowerTransferStatus`,
  `AutomaticEmergencyBrakingState`, `RollingResistanceCoefficient`, `LifetimeDcChargeEnergyKwh`
  (272-276). The two numeric ones use `minimum_delta` + `resend_interval_seconds` so they stay quiet
  while parked; the enum/boolean ones are sampled at 60-300 s. The Semi-only fields (269-271, 277) are
  deliberately not requested.
- Dashboard rows: Vehicle → remote start active, accessory rail; Charging → power transfer status;
  Drive → emergency braking (AEB) state, rolling resistance; Battery → lifetime DC fast-charged (kWh).
  Enums are decoded to their suffix (`Enabled`, `Standby`, ...).
- Tesla gates 272-276 on firmware 2026.32.300 or 2026.38.6 (and 268 on 2026.32+). On older firmware the
  rows stay hidden until the car starts emitting values, exactly as for 260-267 in 1.0.37.
- **The roster hash changes, so autosend re-pushes `fleet_telemetry_config` to the car once** (on the
  first prime cycle after setup is complete; the new hash is stored only after a successful send, so a
  failed send retries). A rejected config is inert: the car keeps streaming its previous config.

### Added — self-driving data and an inferred "FSD in use" indicator
- New **Self-driving** dashboard tile: self-driving miles, total miles (since reset), and the
  self-driving share as a percentage (`SelfDrivingMilesSinceReset` / `MilesSinceReset`, requested with
  `minimum_delta` 1 as Tesla requires; HW4, firmware 2025.44.25.5+). The share is omitted when a counter
  is missing, the total is zero, or the self-driving count exceeds the total (counters reset out of
  sync). Tooltips explain that nothing documents what triggers the "since reset" reset.
- **In use (inferred):** Tesla has no FSD-engaged field, so the add-on infers it: yes when the
  self-driving counter *rose* within the last 3 minutes while the car is moving (gear D/R/N and speed
  above zero). A counter reset (decrease), a repeated value and a buffered resend (`IsResend`) never
  count. Limits: updates only every whole mile (detection lags about a mile, lingers up to 3 minutes,
  and can read "no" under ~20 mph); HW4 + firmware gated; ordinary cruise looks the same in the cruise
  fields. The state is computed server-side (`fields.self_driving_status`, `Store.self_driving`) and
  exposed as `self_driving` per vehicle in `/api/state`.
- Also requested and shown in that tile: `CruiseSetSpeed` and `CruiseFollowDistance` (shared with
  ordinary adaptive cruise, so context only; speed is shown in the car's reported unit).
- The TeslaMate-compatible shim output is unchanged (TeslaMate has no matching fields); the golden
  fixture still passes and a new test pins that. See `docs/teslamate-data-dictionary.md` §9.

### Changed — fleet-telemetry binary now built from upstream commit 18800f77 (Go 1.27)
- The newest tag, v0.9.5 (2026-09-28), has Field enum entries only through 271. Fields 272-277 first
  landed in upstream commit 18800f77 ("Add Semi streaming fields", 2026-10-26, one commit after v0.9.5),
  and the logger names fields via `protos.Field_name`, so any older binary would log them under an
  empty key. Pinned to that commit (supersedes 8fbaa100); it also adds the AEB / power-transfer-status
  value decoders. Its `go.mod` requires Go 1.27, so the build stage is now `golang:1.27-bookworm`.
  Switch back to a tagged image once a release contains 18800f77.
- Version: patch bump, following this changelog's convention (1.0.37 also shipped new fields and a
  binary change as a patch).

## 1.0.37

### Added — eight new Tesla telemetry fields (proto 260–267) on the roster and dashboard
- Requested from the car: `GpsAccuracyMeters`, `GradeEstimatePercent` (Drive), `NominalFullPackEnergyKwh`,
  `BrickSocMinPercent`, `LifetimeEnergyChargedKwh` (Battery), `MaxSpeedToReachDestinationMph`
  (Navigation), `SoftwareUpdateAvailable`, `SoftwareUpdateInProgress` (Software). Noisy numeric ones
  use `minimum_delta` + `resend_interval_seconds` so they stay quiet while parked. The roster hash
  changes, so autosend re-pushes `fleet_telemetry_config` once on boot.
- Dashboard rows: Battery → full pack (nominal), lowest brick SoC, lifetime charged; Drive → grade,
  GPS accuracy (m/ft); Navigation → max speed to arrive; Vehicle → update available / in progress
  (the staged-version "Update" row also reports "installing" from `SoftwareUpdateInProgress`).
- Tesla gates these fields on firmware 2026.32+ (device client 1.3.0). On older firmware the rows
  stay hidden until the car starts emitting values.

### Changed — fleet-telemetry binary built from source (upstream commit 8fbaa100)
- No tagged release (latest v0.9.4) contains the 260–269 Field enum entries yet, and the logger names
  fields via `protos.Field_name`, so an older binary would log every new field under an empty key.
  The Dockerfile now builds the binary the same way upstream's Dockerfile does (static libsodium +
  libzmq, CGO). This also includes v0.9.1–v0.9.4 (VIN-spoofing fix for connectivity records, Redis
  datastore, RFC3339Nano log timestamps — the add-on doesn't parse the log `time` field). The first
  build on the HA host takes several minutes longer.

## 1.0.36

### Added — size-based rotation for the persistent JSONL logs
- `telemetry-log.jsonl` and `fleet-log.jsonl` on the `/data` volume were strictly append-only with no
  cap: confirmed live at 589 MiB / 1.29M lines for telemetry-log alone after ~97 days, growing ~6.4
  MB/day unbounded. Disk headroom is currently ample (192 GB free), but "grows forever" was never the
  intent — it just hadn't been built yet.
- `reclog.RecordLog` now rotates once a file reaches 500 MiB: the current file is gzip-compressed
  alongside itself with a UTC timestamp suffix (`telemetry-log.jsonl.20260921T210500Z.gz`) and a fresh
  file is opened at the original path. Archives are never auto-deleted — that stays an operator
  decision, same as before. Rotation is best-effort: if archiving fails (e.g. disk full), the next
  write just reopens and keeps appending to the same oversized file rather than losing data.
- In-memory size tracking (not a `stat()` per write) keeps the hot path cheap; the check only touches
  disk on the rare rotation itself. (`reclog.py`)

## 1.0.35

### Fixed — VehicleSpeed now zeroed at the source on park, not just gated in the dashboard
- v1.0.34 only patched the dashboard's *display* of a parked car's stale speed. The root cause is in
  the SSOT itself: Tesla signals park via a final `Gear=ShiftStateP` record and never sends a final
  `VehicleSpeed=0`, so `state.py` kept the last raw driving speed in the field map forever, and every
  consumer had to know to gate on `Gear` itself.
- `Store.ingest()` now zeroes `VehicleSpeed` in the field map the moment it observes `Gear=P`, so
  `/api/state`, the TeslaMate shim, and any future sink all see `0` directly — no per-consumer
  gating required. (`state.py`)
- The TeslaMate shim's own `Gear`-gating (`shim_data.py`) is now redundant but harmless (belt and
  suspenders); left as-is.

## 1.0.34

### Fixed — dashboard showed a stale speed reading on a parked car
- `state.py`'s `LIVE_ONLY` contract retains `VehicleSpeed` at its last driving value after park —
  Tesla signals park via a final `Gear=ShiftStateP` record, never a final `VehicleSpeed=0`, so the
  store is expected to keep the raw last reading and have consumers gate it on `Gear`. The TeslaMate
  shim already does this (`shim_data.py`: `speed: ... if driving else 0`), but the dashboard's Drive
  card read `VehicleSpeed` unconditionally, so a car parked right after rolling to a stop at a few mph
  showed that speed indefinitely instead of "parked / idle".
- The Drive card now only reads `VehicleSpeed` when `Gear` is `D`/`R`/`N`, matching the shim's
  driving gate. (`dashboard.html`)

## 1.0.33

### Fixed — dashboard tire pressure warnings rendered as garbage
- `TpmsHardWarnings`/`TpmsSoftWarnings` are a per-wheel `TireLocation` object (one bool per wheel),
  not a scalar. The dashboard was doing `"hard: " + raw(...)`, which stringified the object to
  `"[object Object]"`, and its "is there a warning" check was truthy for *any* non-null object — so
  a garbled warning row showed on every record regardless of whether a tire actually had one.
- The tire pressure card now decodes the object into labeled wheels (Front L/R, Rear L/R) and only
  shows a "Hard warning"/"Soft warning" row when a wheel is actually `true`. Key casing match is
  case/underscore-insensitive (`FrontLeft`/`frontLeft`/`front_left`) since the exact casing the
  telemetry bridge emits wasn't independently confirmed. (`dashboard.html`)

## 1.0.32

### Fixed — elevation EMA now smooths per-position (cuts the residual ascent inflation)
- The v1.0.30 EMA advanced on **every broadcast**, but the sink emits a frame on every field change,
  so most broadcasts share one GPS position (PackCurrent/Soc tick between 1 Hz Location updates). Each
  repeat re-converged the EMA toward the raw DEM at that location, weakening the smoothing — so the
  drive's ascent landed at **696 m** instead of the per-position **589 m** (GPS-era reference ~540 m).
  Root cause confirmed by simulation: 1→4 broadcasts/position drove ascent 589 → 670 → 733 → 794 m,
  with the shipped result sitting at ~2.5×.
- `ElevationSmoother.smooth()` now takes `lat`/`lon` and **advances once per position**: a repeated
  (lat, lon) seeds-from-last (returns the prior value, no advance). Dedup keys on position, never the
  elevation value, so a slow climb that rounds to the same meter still advances. (`elevation.py`,
  `app/sinks/stream.py`)
- The smoother now filters the **unrounded float** DEM and rounds once on the wire (`round_m=False`),
  instead of smoothing pre-rounded integers (~10 m of extra correctness at α=0.2).
- Note: the 60 s gap-reset was *not* the cause — no drive has a position gap over ~30 s, so it only
  ever fires across drives (where it correctly avoids carrying elevation between segments).

## 1.0.31

### Fixed — dashboard Vehicle tile "Last record" (and other relative times) now tick live
- The per-vehicle tiles were only re-rendered on an SSE data push, so relative-time fields like
  **"Last record"** (`ago(last_seen_epoch)`) froze between records — looking stuck at "just now". The
  header's "last record" pill already ticked (it adds elapsed time), but the tiles didn't.
- Split the tile rendering into `renderVehicles()` and re-run it on the existing 1 s ticker (without
  resetting the header time anchor), so `ago()`-based fields count up between pushes and reset when a
  new record lands. Pure dashboard JS. (`app/web/static/dashboard.html`)

## 1.0.30

### Added — causal EMA smoothing of DEM elevation (cleaner ascent/descent)
- Tesla provides no altitude, so the streaming `elevation` column is filled from a local SRTM DEM. The
  per-point lookup is accurate (~2 m vs GPS), but it's a function of the jittery GPS lat/long, so
  horizontal jitter × terrain slope injects noise that — summed over a drive — inflates TeslaMate's
  ascent/descent and elevation-based efficiency.
- New `elevation.ElevationSmoother`: a per-VIN **causal EMA** applied in the stream sink before the
  integer round (resets after a 60 s gap so it never carries across drives; `FT_ELEVATION_EMA_ALPHA`,
  default **0.2**; `>= 1.0` disables). Validated against stored GPS on a climb: **RMSE 1.87 → 1.20 m,
  ascent inflation +20% → ~+5%**. Per-point accuracy is unchanged where the residual is systematic;
  independent of the regen/power path. (`elevation.py`, `app/sinks/stream.py`)

## 1.0.29

### Added — raw-telemetry Console page
- New **🖥 Console** button on the dashboard opens `/console`, a live feed of raw telemetry records as
  they arrive (one row per record: timestamp · VIN · `field=value` pairs), backed by a new
  `/api/console` SSE endpoint (`api.console_stream`) that taps the Store event bus with no coalescing.
  Includes pause/resume, clear, autoscroll, and a field filter.

### Changed — tuning to cut telemetry chatter / cost
- `PackCurrent` `minimum_delta` 0.2 → **0.5 A**, `PackVoltage` 0.5 → **1.0 V** — during charging these
  swing constantly but TeslaMate uses `ACChargingPower`/`DCChargingPower` (not `PackV·PackC`), so the
  finer deltas were the top chatterer; coarser deltas roughly halve it while keeping drive-regen
  resolution fine (~0.2 kW).
- `FT_SLEEP_RECHECK_SECS` default 900 → **1800 s** — halves the no-wake `/products` sleep-confirm poll
  cost (~$2.5 → ~$1.2/mo) while still picking up offline↔asleep↔online transitions.

## 1.0.28

### Added — on-change telemetry (minimum_delta / resend) for accurate regen at low cost
- Tesla's `fleet_telemetry_config` supports per-field **`minimum_delta`** (only send when the value
  moves by ≥ this) and **`resend_interval_seconds`** (heartbeat) in addition to `interval_seconds`.
  Using these gives **dense power while driving** (values swing → 1 Hz) and **near-silence when parked**
  (values stable) — fixing TeslaMate's power/regen-over-dt accuracy without always-on cost.
- **Roster defaults:** `PackVoltage`/`PackCurrent`/`Location` are now drive-grade — `interval_seconds: 1`
  + `minimum_delta` + `resend_interval_seconds: 60`. Conservative deltas/resend added to slow numeric
  fields (`Soc`, `BatteryLevel`, ranges, `InsideTemp`/`OutsideTemp`, TPMS) to cut idle/parked volume.
  Modelled cost ≈ +$2.4/mo (vs +$17.6/mo for always-on 1 Hz), keeping the 30-day total under budget.
- **Wizard "Configure Your Vehicle" step** now exposes **Δ (minimum_delta)** and **↻ (resend)** per
  field alongside the interval, pre-filled with the defaults and editable (clear Δ to stream every
  interval). `fields.effective_roster` preserves these keys; changing the roster auto-resends the
  signed config to the car. (`fields.py`, `app/web/static/wizard.html`)

## 1.0.27

### Fixed — streaming positions stamped with truncated whole-second time → wrong "Energy recovered"
- **Root cause:** the streaming sink stamped each position with the **wall-clock receive time truncated
  to whole seconds** (`event["at"]` → `_epoch_ms` did `int(x)*1000`) instead of the telemetry
  `CreatedAt`. TeslaMate's "Energy recovered" panel integrates regen as `Σ power·dt` over consecutive
  positions **less than 1.5 s apart**; with whole-second timestamps, multiple records in the same
  second collapse to `dt=0` (zero energy) and borderline gaps get pushed past 1.5 s and dropped — so
  regen read ~6–10× low (e.g. drive 1174 showed 0.36 kWh vs a true ~2.8–3.2 kWh). Drives from before
  the SSOT refactor (which used `CreatedAt`) were correct; the refactor introduced the regression.
- **Fix:** the Store now carries each record's telemetry `CreatedAt` on its change event, and the
  streaming sink stamps frames with it (sub-second, falling back to receive time only if absent). The
  on-subscribe re-sync frame uses the latest telemetry `CreatedAt` too, and `_epoch_ms` no longer
  truncates float epochs to whole seconds. `positions.date` is now the telemetry time, matching the
  pre-refactor behaviour. Past drives can't be recovered; new drives integrate correctly.
  (`app/state.py`, `app/sinks/stream.py`, `ws_stream.py`)

## 1.0.26

### Changed — corrected "streaming is free" wording in the UI
- The dashboard Fleet-API pill tooltip and the wizard's telemetry-rate hint said "streaming is free".
  Tesla bills Fleet **Telemetry** streaming too — it's just **far cheaper** than polling `vehicle_data`
  (and isn't counted by the REST call counter). Reworded both to say so accurately. (copy only)

## 1.0.25

### Fixed — `sensor.tesla_speed` stuck at the last speed after parking
- **Root cause:** TeslaMate publishes the MQTT `speed` topic with **retain** and, unlike a handful of
  whitelisted fields, **skips it when the value is nil** (`speed` ∉ `@publish_if_nil` in
  `vehicle_subscriber.ex`). The REST shim reported `drive_state.speed = null` when parked, so
  `summary.speed` was nil → TeslaMate never published an update → the retained last-driving speed stuck
  on the HA sensor (observed: 5 km/h held for hours). (A prior code comment had this backwards —
  assuming a nil/`""` speed *clears* the sensor; it does not.)
- **Fix:** the REST shim now reports `drive_state.speed = 0` (not null) when parked, so TeslaMate
  publishes `0` and the sensor clears. Drives are still gated by `shift_state` (not speed), so a parked
  `0` cannot start a phantom drive. (`app/sinks/shim_data.py`)

## 1.0.24

### Fixed — gear `<invalid>` no longer clobbers the last gear; sleep state now re-confirmed
- **Gear `<invalid>` sentinel (SSOT):** the Store used to *write* Tesla's `Gear="<invalid>"` sentinel
  (clearing the last gear) on the theory it signalled park. Confirmed against the TeslaMate v4.0.1
  source and a live capture (49 gear samples) that this is unnecessary and slightly fragile: park is
  always signalled by an explicit `ShiftStateP` *before* any `<invalid>`, and TeslaMate closes drives
  from the REST poll (a stream `P`/nil frame only triggers an immediate re-poll), never from
  `<invalid>` (which TeslaMate has no case for — it only acts on `D/N/R` and `[nil,"P"]`). `<invalid>`
  is now treated as "no reading" for **all** fields (including `Gear`/`VehicleSpeed`), so the snapshot
  keeps the last *real* gear (`"P"` after a park). Drive-close behaviour is unchanged; one redundant
  clear/event is removed. (`app/state.py`)
- **Sleep state could stick on a stale "offline".** The stream monitor latched the first non-online
  `/products` result and stopped re-polling until telemetry resumed — but a sleeping car never
  streams, so a transient `offline` (Tesla's Fleet API often reports `offline` for a car that later
  settles to `asleep`) stayed stuck for hours. The monitor now **re-confirms** a confirmed
  asleep/offline state via `/products` (a no-wake call) on a cadence (`FT_SLEEP_RECHECK_SECS`, default
  900 s), so an `offline↔asleep↔online` change Tesla reports while the car is silent is picked up.
  The per-VIN monitor tick was extracted to `app/control/monitor.py` and unit-tested. (`app/main.py`)

## 1.0.23

### Fixed — "Configure Your Vehicle" wizard could not load the telemetry catalog
- **Root cause:** key-name mismatch between API and UI. The `/api/wizard/telemetry` endpoint returns the
  rate-limit data under `rate_limit`, but `wizard.html` read it as `TEL.rate`, so `TEL.rate` was
  `undefined` and `TEL.rate.message_limit` threw `TypeError: undefined is not an object`. The thrown
  error dropped the whole step into the "Could not load telemetry catalog" error path.
- **Fix:** the wizard now reads `TEL.rate_limit` to match the API, and is null-safe (falls back to the
  default 1000 msgs / 30 s limit if the key is ever missing) so the catalog renders regardless.

## 1.0.22

### Fixed — TeslaMate stream sink now behaves like Tesla's streaming API (drives close, home charge logged)
- **Root cause:** TeslaMate's stream client/FSM is written against Tesla's exact behavior — Tesla streams
  `data:update` only while driving, then **goes quiet and sends `data:error vehicle_disconnected`** when
  the car parks. While a stream is connected TeslaMate polls REST at the *slow* `default_interval`
  (trusting the stream); the quiet/disconnect is what flips it to the fast `driving_interval` to close
  the drive. Our sink instead **streamed `data:update` continuously, even parked/charging** (shift_state
  ""), so TeslaMate never timed out, never got `vehicle_disconnected`, stayed on the slow poll — and a
  drive could hang open with the subsequent home charge undetected (observed on a park that coincided
  with the cellular→WiFi handoff).
- **Fix:** the stream sink now mirrors Tesla — emits `data:update` **only while driving** (shift_state
  D/N/R); on the drive→park edge sends the final frame then **`data:error vehicle_disconnected`**; stays
  **quiet while parked**; and answers a fresh subscribe with one current frame so TeslaMate's "real
  online" check still passes. TeslaMate then leaves streaming mode → fast REST poll → drive closes and
  the charge is picked up promptly.

## 1.0.21

### Added — telemetry-config editor + Fleet-API call counter
- **The "Configure Your Vehicle" wizard step is now an intelligent editor.** Pick a **profile**
  (*TeslaMate Complete* / *Low bandwidth* / *Custom*), then optionally fine-tune in an advanced,
  grouped accordion: per-field **on/off + interval (s)**, **⭐TeslaMate** badges on fields TeslaMate
  needs, bulk "set interval" per group, search, and a "show all Tesla fields" toggle (the full proto
  enum). A live summary shows enabled-field count, estimated max msgs/min, and a **rate-limit headroom
  gauge** (streaming is free, so the constraint is volume, not cost).
- The roster is no longer hardcoded: `fields.TELEMETRY_FIELDS` is the default; the user's override is
  computed into an **effective roster** that drives `fleet_telemetry_config` (`sendconfig`/`autosend`)
  and the auto-resend fingerprint. The override persists in **shim-state** (the unwatched file) — editing
  it never bounces the telemetry binary.
- **Dashboard now shows a Fleet-API call counter** (`Fleet API: N · M data`) — calls made since the
  add-on started, in-memory, broken down by token/products/vehicle_data. No dependency on the
  diagnostic logs (which remain removable).

## 1.0.20

### Added (Fleet-API bridge — track charging while the telemetry stream is down)
- **Charging/state is now tracked even when the telemetry stream isn't delivering** (e.g. a
  cellular→WiFi handoff that doesn't reconnect, a network blip, or an add-on restart while parked/
  charging). Previously, with telemetry the sole source after the one-time seed, a charge that began
  while the stream was down went unrecorded until the stream came back. A real home charge was lost
  this way.
- A single **stream-health monitor** now polls the Fleet API **only when telemetry isn't flowing**:
  - While the stream is healthy → zero Fleet calls (telemetry remains the source of truth).
  - While the stream is quiet → token + `/products`; if the car is `online` it fetches `vehicle_data`
    and seeds it into the store (the "bridge", capturing charge state/energy/SoC), repeating every
    `FT_BRIDGE_POLL_SECS` (default **300 s**); if `asleep`/`offline` it reports that to TeslaMate.
  - `/products` and `vehicle_data` never wake the car. Polling stops when the stream reconnects or the
    car sleeps; a soft cap bounds a pathologically long stream-down stretch.
- This also covers add-on **start while parked/charging with no stream** — which the v1.0.19
  DISCONNECTED-only sleep worker missed. The v1.0.19 sleep detection is folded into the same monitor.
- A bridge seed keeps the vehicle `online` (via `last_fleet_epoch`) between polls so it isn't tripped
  into the staleness backstop while charging at home.

## 1.0.19

### Added (sleep detection)
- **The add-on now detects sleep promptly and feeds TeslaMate the correct state.** The car announces
  its telemetry socket going down via a connectivity frame (`txtype:"connectivity"`,
  `data.Status:"DISCONNECTED"`); previously that frame was treated like any record and kept the add-on
  "online/streaming" for up to 11 minutes, so TeslaMate's sleep view diverged. Now:
  - On `DISCONNECTED`, after a **settle-down window** (`FT_SLEEP_SETTLE_SECS`, default 60 s — rides out
    transient cellular drops), the add-on makes one lightweight `/products` call (no `vehicle_data`, so
    it **never wakes the car**) to confirm the real state.
  - If confirmed `asleep`/`offline`, the shim reports that state to TeslaMate immediately (the vehicle
    `state` its sleep state-machine reads), instead of waiting out the staleness window. A reconnect or
    any telemetry during the settle window cancels the check. The 11-minute staleness remains as a
    backstop so the state never hangs "online".
- **Dashboard shows sleep status** — the header pill and per-vehicle Status row now render the
  authoritative `online`/`asleep`/`offline` state (sleep takes priority over raw telemetry freshness).

## 1.0.18

### Fixed (dashboard)
- **"Other signals" no longer shows the new SSOT seed fields as raw clutter.** The v1.0.17 seed added
  `ChargerPilotCurrent`, `FastChargerBrand`, and the internal `VehicleConfig` blob to the field map;
  ungrouped, they fell into the catch-all "Other signals" card (with `VehicleConfig` dumped as JSON).
  Now `ChargerPilotCurrent` ("Pilot current") and `FastChargerBrand` ("Fast charger brand", only when
  a real brand) render in the Charging card, and `VehicleConfig` is hidden (redundant with the Vehicle
  card). "Other signals" is back to empty.

## 1.0.17

### Changed (architecture — single source of truth)
- **The Store is now one per-VIN field map that both sources write into**, replacing the previous
  split (live telemetry map + a separate Fleet-API "prime" blob) and the three divergent read-time
  merges (`snapshot`/`merged_fields`/`merged_snapshot` + the shim's raw-prime backfill). That
  divergence was the root cause of the recurring "stuck-driving" / null-distance regressions. Merge is
  now **last-writer-wins** at write time; reads are trivial (`snapshot` / `fields_view`).
- **Fleet API is polled ONCE at startup to seed the structure**, then telemetry is the sole writer
  (no more 30-minute recurring poll). The seed retries only until the first success (creds may arrive
  after the wizard's OAuth; the car may be asleep at boot) and never wakes the car.
- **The two fields Tesla does not stream — `charger_pilot_current`, `fast_charger_brand` — are
  refreshed by a single targeted Fleet API call at the start of each charge session** (triggered off
  the telemetry charge-state transition), instead of the recurring poll.
- `battery_heater_no_power` is now populated **live** from the streamed `NotEnoughPowerToHeat`.
- An `"<invalid>"` sentinel from telemetry no longer clobbers a known-good value (it means "no
  reading") — except for `Gear`/`VehicleSpeed`, where it is the meaningful "parked" signal.
- Behavior-preserving for the streaming case (verified by an equivalence golden, field-by-field, vs
  the pre-refactor output); only inert raw-prime keys TeslaMate ignores are dropped. `fleet-api ->
  fields` mapper renamed `prime_to_fields` → `fleet_api_to_fields`.

## 1.0.16

### Fixed (TeslaMate)
- **Streaming drive power was always 0 (regen/power lost).** The TeslaMate streaming `data:update`
  built its `power` column from a non-existent `Power` field — never in the requested telemetry roster
  — so every driving frame emitted `power=0`, leaving stream-fed `positions.power` and
  `drives.power_max`/`power_min` (and all regen) dead. It now computes power as
  `-PackVoltage*PackCurrent/1000` (kW), gated on driving, exactly like the REST shim. Confirmed
  against a captured drive (real power swung ≈ +12 kW drive / −6 kW regen, all previously logged as 0).
- **Charge cable / fast-charger type carried Tesla's verbose enum prefix.** Live telemetry sends
  `ChargingCableType="CableTypeSAE"`, whose prefix ends in `Type` (not `State`), so `strip_state`
  left it untouched and TeslaMate stored `"CableTypeSAE"` instead of `"SAE"`. New `fields.strip_enum`
  strips the `CableType`/`FastChargerType` prefixes (falling back to `strip_state` for `...State`
  enums) and the shim now uses it for `conn_charge_cable`/`fast_charger_type`.

### Docs
- Added `docs/teslamate-data-dictionary.md` (complete TeslaMate v4.0.1 field/API/unit reference) and
  `docs/teslamate-api-conformance.md` (this add-on's REST+streaming APIs vs that dictionary, with
  the captured-drive ground truth).

## 1.0.15

### Added (diagnostics)
- **Persistent telemetry capture log.** Every ingested record is now teed to an **append-only** JSONL
  file on the persistent `/data` volume (`/data/telemetry-log.jsonl`), so past drives survive add-on
  restarts and can be parsed offline. The live records file lives on `/tmp` (tmpfs) and is wiped at
  boot, which made after-the-fact analysis — e.g. exactly how the `Gear` field behaves when the car
  parks — impossible. The log is **never rotated, truncated, or deleted by the add-on**; it is
  removed only when the add-on is uninstalled (Home Assistant wipes `/data`). It therefore grows
  without bound — the operator owns it. Path via `FT_TELEMETRY_LOG` (empty disables). Writes are
  best-effort and can never take down the ingest tail.
- **Persistent Fleet API call log.** The recurring Tesla Fleet API poll — token refresh,
  `/products`, and `/vehicle_data` (the 30-minute prime) — is appended to a parallel append-only log
  (`/data/fleet-log.jsonl`) with the same durability guarantees, so the poll can be correlated
  field-by-field against the telemetry stream. OAuth tokens are redacted before writing. Path via
  `FT_FLEET_LOG` (empty disables). (One-time wizard calls — OAuth code exchange, partner
  registration, fleet_telemetry_config send — are not yet routed through it.)

## 1.0.14

### Fixed (TeslaMate)
- **Drives recorded a null/invalid trip distance (and a wildly wrong consumption / "energy
  recovered").** TeslaMate anchors a drive's `start_km` to the **first** position it logs for that
  drive. The TeslaMate streaming sink built every frame from a **live-only** snapshot, but `Odometer`
  (and `RatedRange`/`EstBatteryRange`) are slow 60 s telemetry fields that haven't streamed yet at the
  instant a drive begins — so the opening frames carried a **blank odometer**. TeslaMate stored that
  first position with `odometer = null`, which nulled `start_km`, which made `distance =
  end_km − start_km` null. A null/zero distance is also what blows up the per-distance energy figures
  (Wh/km, "recovered"). Observed on every Fleet-Telemetry-era drive; the first real odometer only
  appeared ~10 s in, too late for the start anchor.
  - **Fix:** the streaming sink now reads the Store's **merged superset** (live telemetry overlaid on
    the Fleet-API prime) instead of the live-only snapshot, so a drive's very first frame already
    carries the last-known `Odometer`/`RatedRange` from the prime. Live values still override the
    instant they stream. Ephemeral gear/speed remain live-only (never seeded from the prime), so the
    parked-car "phantom drive" guard is preserved.

### Changed
- **One source of truth for vehicle state.** The dashboard, the TeslaMate REST shim, and the TeslaMate
  streaming websocket now all read the same merged per-VIN superset from the Store (live telemetry as
  the authoritative layer for anything it streams, the periodic Fleet-API prime filling whatever
  hasn't streamed yet). Previously only the dashboard used the merged view while the stream sink read
  live-only and the shim ran its own separate prime-merge — the inconsistency was the root of the
  null-distance bug above.

## 1.0.13

### Added (dashboard)
- **Live push feed (SSE) — the dashboard no longer polls on a fixed 5 s loop.** A new `/api/stream`
  Server-Sent Events endpoint pushes the full superset payload the instant a record lands in the
  Store (reusing the same event bus the TeslaMate stream sink subscribes to). Bursts of field updates
  are coalesced into one payload; a 20 s heartbeat keeps the HA ingress connection open.
- **Robust fallback.** The dashboard subscribes via `EventSource` and renders the instant data
  arrives. If SSE is unavailable, drops (TCP error), or silently stalls behind a proxy (no data and
  no heartbeat for 45 s), it automatically falls back to the 5 s poll; when SSE recovers it stops
  polling again. Browsers without `EventSource` just poll.
- Net effect: updates are now effectively instant instead of up to 5 s stale, with no steady-state
  polling when the stream is healthy. (The per-second header counters remain client-side.)

## 1.0.12

### Fixed (dashboard)
- **Uptime always showed `0m`.** `state_payload` derives uptime from a `start_time`, but the dashboard
  route never passed one, so it defaulted to 0. The ingress app now records its start time and feeds
  it through, so uptime is real.
- **Header counters now tick every second.** The "last record … ago" pill (and uptime) were repainted
  only on each 5 s poll, so the "seconds since last message" appeared frozen. A 1 s client-side timer
  now extrapolates both from the last snapshot using the local clock (skew-immune: only locally
  elapsed time is added to server-accurate values), so they count up smoothly between polls.
  - Note: the dashboard data feed is a 5 s poll of `/api/state` (the websocket on :8081 is the
    separate TeslaMate streaming feed, not the dashboard). A per-second counter is intentionally
    client-side — no point round-tripping the network once a second just to advance a clock.

## 1.0.11

### Added
- **Elevation for TeslaMate drives (local DEM).** Tesla's Fleet API and Fleet Telemetry expose no
  elevation/altitude (the legacy owner-api streaming WebSocket that carried it is gone), so the
  TeslaMate stream's `elevation` column had always been blank — no elevation profiles on drives. The
  add-on now fills it from a local digital-elevation model: on-demand 1°×1° SRTM-derived HGT tiles
  from the **AWS public "terrain-tiles" skadi** dataset (no auth, ~30 m resolution), gunzipped and
  parsed in pure Python (no GDAL), bilinearly interpolated. Only tiles for regions actually driven
  are fetched, and they cache to the persistent `/data/elevation/` volume — so after the first fetch
  in a region, lookups are fully offline, rate-limit-free, and coordinates never leave the box.
  - The lookup is synchronous and non-blocking: a brand-new 1° cell's first frame gets blank
    elevation and the tile downloads in the background, filling subsequent frames. Elevation is
    re-derived from the current lat/long on every streamed frame, so it tracks position changes.
  - **Units:** stored/streamed canonically in **meters** — confirmed correct against TeslaMate's
    source (`vehicle.ex` maps the stream's `elevation` straight into `positions.elevation` with no
    conversion, and TeslaMate's DB is metric; speed/odometer are converted but elevation is not).
  - **Dashboard:** the Drive tile now shows an **Elevation** row that honors the existing units
    toggle — meters in metric, feet in imperial — alongside temperature and distance.
  - On by default; set `FT_ELEVATION=0` to disable, `FT_ELEVATION_DIR` to relocate the cache.

## 1.0.10

### Fixed
- **Phantom speed on the TeslaMate streaming path.** `VehicleSpeed` is an on-change telemetry field,
  so it stops streaming when the car parks and the per-VIN last-values dict keeps reporting the last
  *driving* value (e.g. 37) on every subsequent parked frame. TeslaMate's `summary.ex` publishes
  `mph_to_kmh(speed)` whenever `speed` is non-nil — with **no** `shift_state` gate — so a stale 37
  kept `sensor.tesla_speed` pinned at 37 mph while parked. The streaming builder now gates speed on
  `Gear in (D, R, N)` exactly like the REST shim's `assemble()`, emitting `speed=""` (→ TeslaMate's
  nil fallback clears it) on parked frames.

### Verified, not changed
- **`gui_settings` is intentionally NOT shimmed.** TeslaMate's `tesla_api/vehicle.ex` lists
  `gui_settings` as a struct field but `result/1` never populates it — the section is fetched and
  dropped, with no references to `gui_distance_units`/`gui_temperature_units` in the parser. Adding
  it to the shim would be shape-only with no consumer, so it's deliberately omitted. (The dashboard's
  unit display is served by reverse-mapping the two unit keys to `SettingTemperatureUnit`/
  `SettingDistanceUnit` in `prime_to_fields`, independent of the shim's `vehicle_data` shape.)

## 1.0.9

### Fixed
- **Software-update status now populates from the Fleet-API prime on start** (not only from the live
  stream). `vehicle_state.software_update` is already fetched by the prime; `prime_to_fields` now
  reverse-maps it to `SoftwareUpdateVersion` / `SoftwareUpdateInstallationPercentComplete` /
  `SoftwareUpdateDownloadPercentComplete`, so the Vehicle tile's Update row is correct immediately
  after a restart. (`EnergyRemaining` stays telemetry-only — the Fleet API exposes no energy-in-kWh
  field, only %/range — so it fills within ~30s of streaming.)

## 1.0.8

### Added / Fixed (dashboard)
- **Surface the v1.0.7 telemetry fields on the dashboard.** "Energy left" (`EnergyRemaining`, kWh) now
  populates in the Battery tile. The Vehicle tile shows a software **Update** row, and the Tire tile
  shows TPMS **Warnings** — both displayed only when actually present.
- **No more phantom "installing 1%".** The software-update percent fields report a stray idle value
  (e.g. install = 1) when nothing is updating, so the Update row only appears when a real
  `SoftwareUpdateVersion` is staged (then shows downloading/installing %); otherwise it's hidden.
- The new fields are added to the dashboard's grouped set so they render in their proper tiles
  instead of the raw "Other signals" list.

## 1.0.7

### Added
- **Auto re-send of `fleet_telemetry_config` when the requested-field roster changes.** The add-on
  now fingerprints `TELEMETRY_FIELDS` and stores the last successfully-sent hash in `shim-state.json`
  (the unwatched file). After each prime, if the roster differs (e.g. after an upgrade that adds
  fields), it re-sends the config to the car automatically — no manual "Send to Vehicle" needed. A
  rejected send is **inert** (verified: Tesla validates the config atomically and the car keeps its
  existing config), so a bad roster field can't drop telemetry; the failed send is logged and retried.
- **More telemetry fields requested** (from a completeness review): `EnergyRemaining` (battery energy
  in kWh), `SoftwareUpdateVersion` + install/download percent (OTA status), and `TpmsHardWarnings` /
  `TpmsSoftWarnings` (the car's own tire alerts). `Location` interval tightened 30s → 10s for usable
  drive traces. (These reach the car via the auto-resend above.)
- **`gui_settings` retained and mapped.** It was fetched from the Fleet API then discarded; it's now
  kept and `SettingTemperatureUnit` / `SettingDistanceUnit` are surfaced in the superset.

### Fixed
- `sendconfig.send` now returns the rotated refresh token on failure too (it rotates during the token
  refresh regardless of whether the POST succeeds), so a failed send can't strand a stale token. The
  wizard's manual send persists it on both paths and records the roster hash on success.

## 1.0.6

### Fixed
- **Close superset coverage gaps found by a field-completeness review** (code-only; no change to what
  the car streams):
  - **Live charge rate (and 3 more) no longer masked by a stale prime.** `assemble()` now forward-emits
    `charge_rate` (from `ChargeRateMilePerHour`), `charge_port_latch`, `cabin_overheat_protection`, and
    `vehicle_name` from live telemetry. Previously these were never emitted, so the shim's
    `vehicle_data` always took them from the up-to-30-min-stale prime snapshot — during a charge the
    live rate was silently discarded.
  - **Trip/navigation fields now fill from the Fleet-API prime.** `prime_to_fields` now reverse-maps
    `DestinationName`, `DestinationLocation` (from `active_route_latitude/longitude`),
    `RouteTrafficMinutesDelay`, and `ExpectedEnergyPercentAtTripArrival`, so the dashboard's
    Destination/ETA/traffic/energy-at-arrival rows populate on a parked/just-restarted car.

### Deferred to a follow-up release (touch the vehicle config/command path — verified separately)
- Telemetry roster expansion (`EnergyRemaining`, software-update + TPMS-warning fields, tighter
  `Location` interval) and `gui_settings` mapping — these change `fleet_telemetry_config` and require a
  re-send to the car.
- Auto re-send of `fleet_telemetry_config` when the requested-field roster changes (hash tracked in
  `shim-state.json`).
- Skipped intentionally: synthesizing `DefrostMode`/`HvacPower` from the prime (uncertain value
  semantics — a wrong value is worse than a blank row).

## 1.0.5

### Changed
- **Unified data model: the Store is now the single superset both sources refresh and both
  consumers read.** Previously the dashboard read only live telemetry while the Fleet-API "prime"
  snapshot lived in a separate table that only the TeslaMate shim merged (at request time). After a
  restart — or any time a parked car streams almost nothing (telemetry is on-change) — the dashboard
  was nearly empty even though a full Fleet-API snapshot was available.
  - The Fleet-API prime now lives in the Store alongside live telemetry (one structure per VIN).
  - `Store.merged_fields()` exposes the superset: prime as the base layer, overlaid by live telemetry
    (which always wins). The dashboard renders this, so a freshly-restarted/parked car shows a full
    picture immediately.
  - Ephemeral drive fields (`Gear`/`VehicleSpeed`) are never sourced from the prime (v1.0.4
    principle), so the dashboard never shows a stale gear/speed.
  - The TeslaMate shim keeps its own ephemeral-safe `vehicle_data` projection (it needs prime-only
    fields like vehicle config/media that don't map to telemetry names); it now reads the prime from
    the Store. Each dashboard field also carries its `source` (`telemetry`/`prime`) and the payload a
    `prime_epoch`, for future "live vs snapshot" indicators.

## 1.0.4

### Fixed
- **TeslaMate no longer gets stuck in "driving" after you park.** On park, Tesla streams
  `Gear: "<invalid>"` (its parked sentinel), not `"P"`. Two bugs turned that into a permanently
  open drive:
  - The streaming-ws builder treated a `None` gear as "not ready yet" and **suppressed the frame
    entirely**, so TeslaMate never received the park transition — its last frame still said
    `shift_state=D`. It now emits the frame with `shift_state=""` once a gear has been seen, so a
    park ends the drive (frames are still suppressed before the first gear is ever seen).
  - The Fleet-API shim **backfilled `shift_state`/`speed` from the prime snapshot**, which can be up
    to one re-prime interval (30 min) stale. A poll after parking kept reporting "driving at 38" from
    a snapshot captured mid-drive. Ephemeral drive-state fields are now live-or-nothing — never
    inherited from prime. (Static/charge/climate fields still backfill from prime as before.)

## 1.0.3

### Fixed
- **Hardened reliability after a code review.** Four latent failure modes:
  - A malformed telemetry record (non-dict `data`) would raise inside ingest and kill the single
    records-tail thread, silently freezing every surface. Such frames are now skipped; the tail also
    isolates per-record errors and self-restarts if it ever exits.
  - The four async listeners (dashboard/wizard, shim, streaming ws, pubkey) plus the stream sink ran
    under a single `asyncio.gather` with shared fate — one crash took the rest down. Each is now
    supervised independently and restarts on failure.
  - The records JSONL in `/tmp` (tmpfs/RAM) grew unbounded, truncated only at boot. It is now capped
    (200 MB) and truncated in place when exceeded.
  - `charge_energy_added` in the Fleet-API shim always read an always-`None` baseline slot, so it
    never reported energy added during a charge. The baseline is now tracked live by the Store at
    charge-session start and read from there.

## 1.0.2

### Fixed
- **Telemetry no longer drops when the refresh token rotates.** Tesla rotates the refresh token on
  every use (priming, send-config). The v1.0.0/1.0.1 send-config route persisted the rotated token
  to `wizard-config.json` — the file `run.sh` watches as its restart signal — which bounced the
  fleet-telemetry binary and dropped the vehicle's mTLS connection (telemetry gap until Tesla
  reconnects). Operational token rotations now go to `shim-state.json` (unwatched), matching v0, so
  the binary is never restarted by a token rotation. `wizard-config.json`'s `shim_refresh_token`
  stays only the initial OAuth seed.

## 1.0.1

### Fixed
- **Wizard 404 / dashboard endpoints.** The v1.0.0 rewrite served the dashboard/wizard pages but
  exposed the wrong API paths — the (verbatim) UI calls `/setup` and `/api/wizard/*`
  (config/save/state/hostports/keypair/oauth-url/oauth-exchange/register-partner/npm-proxy-host/
  npm-stream/check), and `/` redirects to `./setup` until setup completes. Restored that exact
  contract, and ported the wizard-state, host-port lookup, and pubkey/cert/records checks that were
  missing. The setup wizard works again.

## 1.0.0

### Changed — unified app rewrite (no user-facing setup changes)

The add-on's glue layer was rewritten into a **single async Python app** (`app/main.py`): one
records tail feeds one in-memory per-VIN **Store** + event bus, and every surface is served from it
— the **dashboard + setup wizard** (ingress), the **Fleet-API shim** (`:8085`), the **TeslaMate
streaming websocket** (`:8081`), and the **public-key** `.well-known` listener (`:8100`).

This replaces the previous four glue processes (separate dashboard, shim, bridge, and a **Node**
websocket server) and removes their duplication:

- **Node removed** — the TeslaMate streaming server is now native Python (`websockets`).
- **One records reader** instead of three near-identical tail loops.
- **One field model** (`fields.py`) — the meta-key sets, enum/gear/location decoders, the
  telemetry↔vehicle_data mapping, and the telemetry field roster live in exactly one place.
- **One NPM client** — the bash `fetch-npm-cert.sh` is gone; cert fetch + proxy-host/stream
  provisioning are unified in Python.
- ~2,800 lines of duplicated/dead code removed; the app ships with a `pytest` suite.

The setup wizard, configuration schema (`wizard-config.json`), and all integrations (TeslaMate
shim + streaming, MQTT, Pub/Sub) are unchanged — no reconfiguration needed on upgrade.

## 0.10.16

### Fixed
- **Door rows no longer pulse "closed" every tick.** The change-pulse animation keyed rows by
  label text alone; after the Doors/Windows split both tiles have rows labelled "Front left" etc.,
  so the keys collided and the door rows flashed on every refresh even with unchanged data. Rows
  are now keyed by tile title + label.

### Changed
- **Map fills its tile.** The map card is now a flex column and the iframe grows to fill the
  available height, so it matches the height of neighbouring tiles instead of leaving a gap below a
  fixed-height map.

## 0.10.15

### Removed
- **All car-wake code.** The shim no longer ever calls Tesla's `wake_up`. `prime_once()` simply
  skips any vehicle that isn't already `online` and reads `vehicle_data` only for awake cars.
  Removed `_wake`, the `shim_wake_on_prime` option, the `FT_SHIM_WAKE_ON_PRIME` env, and its
  `run.sh` plumbing. (Fleet API `vehicle_data` is read-only and never woke a car anyway; the prior
  `wake_up` attempt was also being rejected with HTTP 406.) Wake the car from the Tesla app if you
  want a fresh cold-start snapshot.

### Changed
- **Dashboard: map tile now flows with the other tiles.** The Location/map card lives inside the
  tile grid as a 2-column-wide tile, so it sits beside other cards when the window is wide instead
  of always dropping to its own full-width row. Collapses to a single column on narrow screens.
- **Dashboard: split "Doors & windows" into separate "Doors" and "Windows" tiles**, each listing
  one labelled row per door/window (Front left / Front right / Rear left / Rear right, plus Frunk
  and Trunk for doors). Every door now shows its own open/closed state — previously a single summary
  row could obscure multiple open doors.
- **Dashboard: Destination shows "Not Set"** when there is no active route (empty / `None` / null),
  instead of hiding the row.

## 0.10.14

### Fixed
- **"Send to Vehicle" no longer fails with `unknown field NetworkInterface`.** v0.10.13 added
  `NetworkInterface` to the streamed telemetry config, but that name is not part of Tesla's
  telemetry `Field` enum, so the vehicle rejected the entire `fleet_telemetry_config` payload.
  Removed it from the config. The other seven fields restored in v0.10.13 are valid and remain.
  `NetworkInterface` had no `vehicle_data` prime source either, so the dashboard "Network" row was
  never going to populate — no functionality is lost. **Re-send the vehicle config (wizard step 13).**

## 0.10.13

### Fixed
- **Restored telemetry fields the dashboard expects but the refactor had dropped.** Added back to
  the vehicle telemetry config (and the cold-start prime where available): `ChargeRateMilePerHour`
  (charging mi/h), `ChargePortLatch`, `CabinOverheatProtectionMode`, `VehicleName`,
  `NetworkInterface`, and `LocatedAtHome` / `LocatedAtWork` / `LocatedAtFavorite` (the 🏠/🏢/⭐ map
  label). These rows were always blank because the fields were never requested from the vehicle.
  **Re-send the vehicle config (wizard step 13) to start streaming them.**
  (`ChargeState` is intentionally a fallback for the streamed `DetailedChargeState`; `EnergyRemaining`
  has no telemetry source and stays hidden.)

## 0.10.12

### Fixed
- **Window states showed a bare "0".** Window fields arrive as a number (0 = closed, >0 = open) or
  an enum string; the dashboard now maps them to "closed" / "vented" / "open" instead of printing
  the raw value.

## 0.10.11

### Changed
- **Dashboard: categorized the "Other signals" fields into proper tiles.** Pack voltage/current,
  battery heater and low-power-to-heat now sit in Battery; requested/max charge current in Charging;
  driver/passenger set temps, preconditioning, defrost and rear defrost in Climate; model, trim,
  color and wheels in Vehicle. Added a new **Navigation** tile (destination, ETA, traffic delay,
  energy at arrival, route updated) and it **parses `DestinationLocation`'s lat/lon JSON** into a
  clickable map link. "Other signals" now only shows genuinely unknown fields.
- **Wizard: the `tesla.com/_ak/<domain>` pairing link is now clickable** (opens in a new tab), in
  addition to the copy box.
- **Dashboard: the value-changed pulse now fades over 2s instead of 5s.**

## 0.10.10

### Added
- **New "Pair Virtual Key" step** before sending the vehicle telemetry config. Tesla requires the
  owner to approve the app's key on each vehicle (via the `https://tesla.com/_ak/<domain>` deep
  link in the Tesla app) before it accepts any signed command, so the `fleet_telemetry_config` send
  would otherwise fail. The step shows the copyable deep link and is gated before the send step.

## 0.10.9

### Fixed
- **Step 9 "Create Stream" hung indefinitely.** `server.py` referenced a `TELEMETRY_PORT` constant
  that was never defined (it only existed as a shell variable in `run.sh`), so the stream-creation
  and host-ports endpoints raised a `NameError` and returned no response — the wizard sat on
  "Creating the Stream in NPM…". Defined `TELEMETRY_PORT` (default 4443, overridable via
  `FT_TELEMETRY_PORT`, exported from `run.sh`).

## 0.10.8

### Changed
- **Step 9 "Create the Stream" text updates live as you change the telemetry port.** The displayed
  public port (in the description, router-forward note, and manual instructions) now updates on each
  keystroke without re-rendering the step, so it always reflects the value in the port field.

## 0.10.7

### Changed
- **Auto-detect the add-on's host-mapped ports for the NPM forward target.** The stream and
  public-key proxy host now forward to the actual host port the add-on is mapped to (read live from
  the Supervisor `/addons/self/info` Network settings) instead of assuming a 1:1 mapping — so it's
  correct even if you remap ports in the Network tab. Step 9 now shows the exact forward target
  (`<forward_host>:<host_port>`), and notes the host is your NPM setting while the port is detected
  from the add-on settings.

## 0.10.6

### Added
- **Step 9 auto-creates the NPM telemetry Stream.** Like the public-key proxy host, the wizard now
  creates the TCP-passthrough Stream for you via the NPM API (incoming telemetry port → HA host
  `:4443`, no SSL termination). Reuses an existing stream on that port if present. Manual
  instructions remain available as a fallback under a collapsible section.

## 0.10.5

### Security
- **Bounded the public-key reachability check against SSRF.** v0.10.4 relaxed the resolved-IP guard
  to support split-horizon DNS, which would also have allowed probing loopback/link-local targets
  (e.g. `169.254.169.254`). The check now hard-rejects loopback, link-local, multicast, unspecified
  and reserved addresses, allows only RFC1918 private IPs (the legitimate LAN-hairpin case) with a
  warning, relies on TLS certificate verification as the guard against reading data from internal
  hosts, and no longer echoes raw connection errors (removing a port-scan oracle).

## 0.10.4

### Fixed
- **Public-key check no longer fails on split-horizon DNS / NAT hairpin.** Inside many LANs the
  public domain resolves to a private IP, which made the step-6 reachability test reject it with
  "Domain must resolve to a public IP address". The private-IP case is now a non-blocking
  **warning**; the check still fetches the key and additionally verifies the served key matches the
  one the add-on generated. A note reminds you to confirm the domain is reachable from the public
  internet so Tesla can fetch it.

## 0.10.3

### Changed
- **Reordered the wizard so the domain/public key is set up before Tesla credentials.** Tesla's
  developer portal only issues a Client ID/Secret once it can validate the public key at your live
  domain, so entering credentials first was a dead end. New order: NGINX Proxy Manager → generate
  signing key → public-key domain + auto proxy host → verify public key → **then** create the Tesla
  app and paste its Client ID/Secret → register partner. The Tesla-app step now shows the exact
  Allowed Origin and Redirect URI to use.

## 0.10.2

### Fixed
- **Wizard "Next" stayed disabled after filling fields.** The credential steps gate Next on the
  config object, but inputs only wrote to it on blur and never refreshed the nav, so a fully
  filled form left Next greyed out. Inputs now update live on every keystroke (`oninput`) and
  refresh the nav immediately; the domain is also flushed to the server before the proxy-host call.

## 0.10.1

### Fixed
- **Fresh-install startup crash.** The bashio interpreter runs scripts with
  `errexit`/`nounset`/`pipefail` enabled; on a fresh install (no config file yet) the supervision
  loop's first benign non-zero test silently killed `run.sh` right after the wizard started, so
  the add-on exited (state "error") before the wizard was usable. `run.sh` now explicitly disables
  those strict modes (it handles its own errors), so the wizard stays up on a clean install.

## 0.10.0

### Changed (breaking — re-run setup)
- **Wizard-driven configuration.** The add-on Configuration page is gone. Everything is now
  configured through the built-in setup wizard, which writes a single local config file
  (`/data/wizard-config.json`). Existing installs are **not** migrated — open the add-on and run
  the wizard again. Back up your old option values first if you need them.
- **Inverted startup.** The setup wizard/dashboard now always starts first and never fails on a
  fresh, unconfigured install. The TLS-cert fetch, the `fleet-telemetry` binary, the TeslaMate
  shim and the bridge are started reactively once the wizard has written enough config, and
  restart automatically when settings change — no add-on restart needed.

### Added
- **Add-on generates and hosts the signing keypair.** The wizard creates the EC key pair, serves
  the public key on a dedicated internet-facing listener (port `8100`), and **auto-creates the
  NGINX Proxy Manager proxy host** (HTTPS :443 + Let's Encrypt) for the `.well-known` path.
- **Automated Tesla partner registration** (client-credentials grant) and a **guided OAuth login**
  that captures the user-context refresh token via the authorization-code flow.
- **Single-domain setup.** Because the telemetry port is configurable, one domain can serve both
  the public key (proxy host on :443) and the telemetry stream (NPM Stream on the chosen port).

### Removed
- All `options:`/`schema:` entries from `config.yaml`, and the `share:ro` mapping (the private key
  is now generated at `/data/keys/private-key.pem`).

## 0.9.9

### Fixed
- **Shim `drive_state.power` is now an integer.** TeslaMate's Ecto schema requires power as
  `integer` (kW, rounded), but the shim was returning a float (e.g. `21.9`), causing an Ecto
  changeset validation error and a TeslaMate crash loop on every drive poll.

## 0.9.8

## 0.9.7

### Changed
- **Wizard step 9 now has a configurable port field** (default 4443). The port is saved to
  wizard state, shown in the example JSON preview, and passed through to the vehicle config.

## 0.9.6

### Fixed
- **Telemetry config now uses port 4443** (direct mTLS, bypassing NPM). Port 443 routed through
  NPM's HTTPS proxy, which terminates TLS and breaks mTLS. Port 4443 is forwarded at the router
  level directly to the add-on, preserving the end-to-end TLS required for vehicle connections.

## 0.9.1

### Changed
- **Wizard step 9 now sends the telemetry config directly** instead of showing a curl command.
  A "Send to Vehicle" button calls the add-on backend, which uses the stored shim credentials
  and app private key via `tesla-http-proxy`. On success step 9 is auto-marked done.

## 0.9.0

### Changed
- **`fleet_telemetry_config` now uses the correct signing flow.** The endpoint requires JWS command
  signing via `tesla-http-proxy` — a plain Bearer-token POST always returns a generic 404. The
  function now uses the `teslamate_shim_*` refresh token (user-context, `grant_type=refresh_token`)
  instead of the developer client credentials, routes the request through a locally spawned
  `tesla-http-proxy` instance that signs the payload with the app EC private key, and targets
  the bulk `POST /api/1/vehicles/fleet_telemetry_config` endpoint with a `vins` array. The
  `developer_*` credential options remain in the configuration for partner account operations.

### Added
- **Bundled `tesla-http-proxy` binary** (`vehicle-command v0.4.1`, built from source in a Go
  multi-stage Dockerfile stage). The binary is installed at `/usr/local/bin/tesla-http-proxy`.
- **`share:ro` volume mount** — the add-on now reads the app EC private key from
  `/share/tesla-fleet/private-key.pem`. Place your Tesla developer private key there before
  triggering `send_telemetry_config`.

## 0.8.8

### Added
- **Dedicated developer credential options** (`developer_client_id`, `developer_client_secret`,
  `developer_fleet_api_host`) in the add-on Configuration tab. These are used for the Tesla
  client credentials OAuth grant (`grant_type=client_credentials`) which authenticates the
  developer/partner directly — no user token involved. Required for partner-level operations:
  sending `fleet_telemetry_config` to vehicles and managing the partner account registration.
  The TeslaMate shim credentials (`teslamate_shim_*`) remain separate — those use the
  authorization code flow (user refresh token) for vehicle data polling.

## 0.8.2

### Bug Fixes
- **`send_telemetry_config` now actually works.** The Tesla shim credentials (`client_id`,
  `refresh_token`, `fleet_api_host`) were not being exported into the server process's environment
  in `run.sh` — they were only set before the shim process launched. Fixed by exporting the full
  set of `FT_SHIM_*` env vars before the server is started.

## 0.8.1

### Added
- **`send_telemetry_config` wizard check endpoint.** `POST /api/wizard/check` with
  `{"check":"send_telemetry_config","domain":"...","region":"na"}` uses the stored Tesla credentials
  to refresh an access token, then POSTs the full 57-field `fleet_telemetry_config` to every vehicle
  in the account. CA chain is read from the existing NPM cert file and injected automatically.

## 0.8.0

### Added
- **Massively expanded TeslaMate data coverage.** The shim now maps significantly more streaming
  telemetry fields to TeslaMate's Fleet API response format, eliminating data gaps that were
  previously only filled (partially) by the prime snapshot:
  - **Charge state**: `battery_heater_on`, `not_enough_power_to_heat`, `charge_current_request`,
    `charge_current_request_max`, `charge_port_door_open` — TeslaMate stores these in both the
    `charges` and `positions` tables; they were previously absent from streaming responses.
  - **Climate state**: `is_preconditioning`, `is_front_defroster_on`, `is_rear_defroster_on`,
    `battery_heater` — all four were missing from the assembled climate response.
  - **Vehicle state**: `fd_window`, `fp_window`, `rd_window`, `rp_window` — window positions
    (0=closed, 1=venting, 2=open) now populated from streaming `FdWindow`/`FpWindow`/`RdWindow`/
    `RpWindow` enum fields.
  - **Drive state**: `active_route_destination`, `active_route_miles_to_arrival`,
    `active_route_minutes_to_arrival` — now populated from the streaming `DestinationName`,
    `MilesToArrival`, `MinutesToArrival` fields (not only from the prime snapshot).
- **Two new helper functions** in the shim (`_window_state`, `_defrost_on`) that parse the
  enum-string format Tesla streaming uses for windows and defrost mode.
- **`_prime_to_fields()`** in the dashboard extended to map the same new fields from the prime
  snapshot into the streaming field namespace, so the dashboard displays them correctly on startup
  before the live stream has supplied them.
- **Wizard fleet_telemetry_config expanded from 12 to 57 fields.** The recommended config in
  setup wizard Step 9 now includes every streaming field the shim reads: energy counters
  (`ACChargingEnergyIn`, `DCChargingEnergyIn`), pack power (`PackVoltage`, `PackCurrent`), all
  range estimates, charger detail, battery heater state, preconditioning, defroster, window
  positions, GPS heading, TPMS pressures, odometer, firmware version, lock/sentry, and door/window
  states. Users who re-send the config to their vehicle unlock full data capture.

## 0.7.10

### Added
- **Navigation destination and ETA in the Drive card.** The dashboard now shows the active navigation
  destination and estimated arrival (miles + minutes) when the car is navigating. The data comes
  from the prime snapshot immediately on startup, and from live streaming telemetry once the
  vehicle's `fleet_telemetry_config` includes the new fields. The suggested config in the setup
  wizard (Step 9) now includes `Destination`, `MilesToArrival`, and `MinutesToArrival` — re-send
  the config to your vehicle to enable live updates. Until then, the destination shown reflects
  the prime snapshot (updated on each add-on restart).

## 0.7.9

### Bug Fixes
- **Charging state no longer stuck at stale "Disconnected" after add-on restart.** On warm-start,
  `DetailedChargeState` and `ChargeState` are now cleared from the reloaded fields, joining the
  movement fields (`Gear`, `VehicleSpeed`, etc.) dropped in v0.7.8. Without this, a shim restarted
  while the car was driving would warm-start with `DetailedChargeState=Disconnected`, and the prime
  (fetched fresh from Tesla on each startup) could not override it — because the prime fill-in only
  applies when the assembled value is `null`. TeslaMate would therefore see `charging_state:
  Disconnected` even while the car was actively charging on arrival, missing the entire charging
  session until the first new stream record arrived. Clearing these on warm-start lets the fresh
  prime supply the correct `charging_state` immediately.

## 0.7.8

### Bug Fixes
- **Stale gear/speed no longer served after add-on restart.** On warm-start, the shim reloads
  its persisted fields — including `Gear` and `VehicleSpeed` from the last telemetry record before
  shutdown. If the car was moving when the add-on restarted and then went quiet (e.g., parked and
  slept immediately), the shim would keep serving the old `shift_state=R, speed=3 mph` data for
  up to 11 minutes (the online-window expiry), causing TeslaMate to log the parked car as still
  driving. Fixed by clearing `Gear`, `VehicleSpeed`, `PackCurrent`, and `PackVoltage` from the
  warm-started state — these are instantaneous and meaningless across a restart. Static accumulated
  fields (SoC, Location, Range, etc.) are retained as before.

## 0.7.7

### Bug Fixes
- **Prime snapshot `<invalid>` strings no longer passed through to TeslaMate.** When live telemetry
  hasn't yet provided a value, `vehicle_data()` fills gaps from the prime snapshot. However the prime
  — a real Tesla Fleet API response — contains `"<invalid>"` strings for fields like
  `conn_charge_cable`, `fast_charger_brand`, and `fast_charger_type` when the car is not charging.
  These were being forwarded to TeslaMate as-is instead of treated as absent. Fixed by skipping
  `"<invalid>"` and `"invalid"` values in the prime fill loop (same sentinel values that
  `_strip_state()` already filters for live telemetry fields).

## 0.7.6

### Bug Fixes
- **`drive_state.power` sign was inverted.** `PackCurrent` in Tesla's streaming telemetry is
  negative when the battery is discharging (driving) and positive during regen — the opposite of
  the Fleet API's `drive_state.power` convention (positive = consuming, negative = regenerating).
  The shim was computing `pv × pc / 1000` which gave negative power the entire time the car was
  driving, causing TeslaMate to log every trip as net-regeneration. Fixed to `-pv × pc / 1000`.

## 0.7.5

### Bug Fixes
- **`charge_limit_soc` now tracks live telemetry.** The shim's `_assemble()` was not reading
  `ChargeLimitSoc` from the stream, so TeslaMate always saw the prime snapshot value (e.g. 80%)
  even when the car's actual limit changed (e.g. to 50%). Fixed by including it in the assembled
  `charge_state`.

## 0.7.4

### Bug Fixes
- **Dashboard blank after v0.7.2.** `HvacFanStatus` arrives from the live telemetry stream as an
  integer (e.g. `8`), but the fan row lambda called `.replace()` on it — integers don't have
  `.replace()`, causing a TypeError that crashed `buildCards()` and left the entire vehicle grid
  empty. The lambda now handles both integer values (`8` → `"Speed 8"`, `0` → `"Off"`) and enum
  strings.

## 0.7.3

### Bug Fixes
- **Prime snapshot now fills in missing Climate and Battery fields.** `_prime_to_fields` was not
  mapping `fan_status` → `HvacFanStatus`, `driver_temp_setting` → `HvacLeftTemperatureRequest`,
  `passenger_temp_setting` → `HvacRightTemperatureRequest`, `charge_limit_soc` → `ChargeLimitSoc`,
  `charger_phases` → `ChargerPhases`, or `fast_charger_present` → `FastChargerPresent`. The
  dashboard now shows all of these from the initial prime rather than waiting for live telemetry.
- **Shim `fan_status` was always null when derived from streaming telemetry.** `HvacFanStatus`
  arrives as an enum string (e.g. `HvacFanStatusSpeed3`) but the shim passed it to `_round_int()`
  which can't parse strings. Fixed with a dedicated `_fan_speed()` parser.

## 0.7.0

### Added
- In-app onboarding wizard at `/setup` — guides new users and TeslaMate migrators through the full setup process step by step
- Auto-redirects to wizard on first install (before wizard is marked complete)
- Live public key URL check for Tesla developer app setup (Step 4)
- Live certificate verification check from within the wizard (Step 8)
- Pre-generated copy-paste payloads: EC key commands, partner registration curl, fleet_telemetry_config JSON and curl
- TeslaMate integration path selector with pre-filled env var blocks (Step 10)
- Real-time verification screen polls for certificate and first telemetry record (Step 11)
- "Setup Guide" button in dashboard header for post-setup reference
- Wizard state persisted to `/data/wizard-state.json` — resume mid-flow after add-on restart

## 0.6.6

### 🐛 Bug Fixes
- **`charge_energy_added` was double-counting energy.** `ACChargingEnergyIn` (AC wall draw) and
  `DCChargingEnergyIn` (energy stored in battery) measure the same energy at opposite sides of
  the onboard AC→DC converter — summing them counted each kWh twice. The shim now uses only
  `DCChargingEnergyIn` (battery-stored, matching what Tesla's Fleet API reports), falling back to
  AC if DC hasn't arrived yet.

## 0.6.5

### 🐛 Bug Fixes
- **`charger_power` is now an integer (kW).** The shim was returning a float which TeslaMate's
  changeset rejected with "is invalid". Fixed to match the real Fleet API's integer type.

## 0.6.4

### ✨ Improvements
- **Auth-free TeslaMate operation.** The shim now accepts `POST /token` requests and returns a
  synthetic bearer token (`qts-` prefix, 8 h expiry). Point TeslaMate's `TESLA_AUTH_HOST` at the
  shim (`http://<addon-host>:8085`) and sign it in with any dummy tokens — it will "refresh"
  against the shim forever, making zero real Tesla auth calls. The shim's own priming still uses
  the real add-on credentials directly.

## 0.6.3

### ✨ Improvements
- **Dashboard now reflects the shim's primed snapshot.** The ingress dashboard reads the shim's
  persisted state and fills any gaps the live stream hasn't provided (and shows fields telemetry
  never carries — car type/trim/color, real display name). Live telemetry still wins for everything
  it provides; the prime just makes the dashboard complete immediately after a restart instead of
  looking empty while slow fields trickle in.

## 0.6.2

### ✨ Improvements
- **Priming wakes a sleeping car** to grab a complete fresh snapshot on startup (add-on restarts are
  rare, so the battery/cost impact is negligible and you always get full data). New option
  `teslamate_shim_wake_on_prime` (default on) — set off to keep the old behavior of skipping cars
  that are asleep. `wake_up` is exempt from command-signing; if Tesla rejects it the shim gives up
  gracefully and falls back to telemetry.

## 0.6.1

### 🐛 Bug Fixes
- **Synthetic vehicle IDs now fit in IEEE-754 safe-integer range (< 2^53)**, like real Tesla IDs, so
  JSON consumers that parse numbers as doubles can't silently round them. (Elixir/TeslaMate was
  unaffected, but it's the correct, portable behavior.)

## 0.6.0

### ✨ Shim: generic identity + optional self-priming
- **No hardcoded vehicle identity.** The shim now discovers vehicles from the telemetry stream (and
  from the prime), supports multiple cars, and synthesizes a stable id/vehicle_id deterministically
  from each VIN (TeslaMate dedups by VIN and just echoes the id back). Nothing vehicle-specific is
  baked into the image — the add-on works for any TeslaMate user.
- **Optional self-priming.** Set `teslamate_shim_client_id` + `teslamate_shim_refresh_token` (your
  own Tesla app credentials) and on startup the shim makes **one** real Fleet-API call to discover
  the vehicle list and prime a complete snapshot per *online* car — including fields telemetry never
  carries (`vehicle_config`, display name, etc.). Live telemetry overlays the dynamic fields. The
  call is **wake-guarded** (skips cars that are asleep) and costs ~$0.002 per restart. Rotated
  refresh tokens are persisted; `teslamate_shim_fleet_api_host` selects the region (defaults to NA).
  Leave the credentials blank to run telemetry-only.

## 0.5.1

### 🐛 Bug Fixes
- **Shim readiness no longer requires `Odometer`.** A parked car doesn't re-emit `Odometer` (it only
  ticks on its timer / while driving), so requiring it kept a parked car pinned to `asleep` after a
  cold start. Readiness now needs only battery + location; `Odometer` flows into `vehicle_data` when
  present and persists across restarts.

## 0.5.0

### ✨ New: Fleet-API shim for TeslaMate (experimental)
- A new local HTTP server on **:8085** answers the three read-only Fleet API endpoints TeslaMate v4
  polls (`/api/1/products`, `/api/1/vehicles/{id}`, `/api/1/vehicles/{id}/vehicle_data`), assembling
  the response entirely from the live telemetry stream. Point TeslaMate's `TESLA_API_HOST` at this
  add-on and set each car's **`use_streaming_api = false`**, and TeslaMate gets its data from here at
  **zero Fleet-API cost** (streaming is free; this never polls Tesla). Token refresh still goes to
  real Tesla via `TESLA_AUTH_HOST`.
- **Cold-start safe**: reports the car `asleep` until the essential fields are present (and answers
  `vehicle_data` with a fuse-safe `408` if asked early), so TeslaMate keeps polling and never
  receives a half-populated snapshot. Latest state is checkpointed to `/data` for warm restarts.
- Still validating power sign/scale, charge-energy deltas, and gear/charge-state strings against a
  real drive + charge; those mappings are isolated.

### 🐛 Bug Fixes
- **Split "Doors & windows" out of Security and de-cram the windows.** Windows used to render as one
  jammed cell (`FL PartiallyOpen, FR PartiallyOpen, …`). Now Security (locked/sentry) is its own card,
  and each window gets its own labelled row (Front left / Front right / Rear left / Rear right) with a
  humanized status (`PartiallyOpen` → `Partially Open`).

## 0.4.6

### ✨ Dashboard reorganization
- With the expanded telemetry field set, every extra signal was piling into one "Other signals"
  box. The dashboard now groups them into themed cards: **Battery** (SoC + range + energy + limit),
  **Charging** (full detail only while charging, compact state otherwise), **Drive** (speed/gear/
  heading/odometer), **Climate**, **Security & access** (locks/sentry/doors/windows), **Tire
  pressure**, and **Vehicle** (name/VIN/software/network).
- **Cleaner values**: verbose telemetry enums are shortened (`DetailedChargeStateDisconnected` →
  `Disconnected`, `WindowStateClosed` → `Closed`), the `<invalid>` sentinel is hidden instead of
  shown, `DoorState` is parsed to friendly names (incl. Frunk/Trunk), and units follow the car's
  settings (°F, psi, mph, mi). "Other signals" now only shows genuinely ungrouped fields.

### 🐛 Bug Fixes
- **Merge the duplicate "Location" / "Location map" sections into one.** The coordinates and the
  map are now a single "Location" card; the coordinate text updates in place each refresh while
  the map iframe is still only reloaded when the vehicle moves (no flashing).

## 0.4.4

### 🐛 Bug Fixes
- **Fix dashboard `/api/state` crash (`KeyError`) when a vehicle's first record is location-only.**
  A vehicle could appear in the latest-values map before it had any SoC/speed history (e.g. the
  stream's first post-restart record carries only `Location`), making `build_state` raise a
  `KeyError` and the dashboard return 500. History lookups now default safely.

## 0.4.3

### 🐛 Bug Fixes
- **Dashboard map no longer flashes on refresh.** The page used to rebuild its entire contents
  every 5 seconds, which destroyed and recreated the OpenStreetMap embed each time — making the
  map reload (flash) on every poll even when the vehicle hadn't moved. The dashboard now updates
  values in place and only reloads the map when the vehicle's position actually changes (so it's
  static when parked, and refreshes just once per new GPS point while driving).

## 0.4.2

### ✨ Improvements
- Dashboard now shows the **add-on version** (header chip + footer), sourced from the Supervisor
  `BUILD_VERSION` build arg.
- Renamed the sidebar panel to **Tesla Telemetry**.

## 0.4.1

### 🐛 Bug Fixes
- **Bundled websocket server: use the HTTP-receiver variant.** The published `myteslamate/websocket`
  image is the Google Pub/Sub *pull* variant (crashes without `/key.json`). Vendor the upstream
  `master` source instead — the `POST /` receiver with no GCP dependency — and npm-install it at
  build, so the self-hosted glue path works without any cloud credentials.

## 0.4.0

### ✨ New Features
- **Bundled TeslaMate websocket server**: set `enable_teslamate_bridge` to run the
  [MyTeslaMate websocket server](https://github.com/MyTeslaMate/websocket) *inside* this add-on
  (on port 8081) right next to the telemetry receiver — no separate container. The built-in glue
  forwards decoded records to it locally, and TeslaMate streams from it. `teslamate_bridge_url`
  remains as an optional override to point at an external websocket server instead.
- The websocket server app is vendored from the upstream image (pinned by digest) and run with the
  add-on's Node runtime.

## 0.3.0

### ✨ New Features
- **TeslaMate bridge (self-hosted, no Google Pub/Sub)**: optional `teslamate_bridge_url` option.
  When set, the add-on forwards decoded telemetry records to a [MyTeslaMate websocket
  server](https://github.com/MyTeslaMate/websocket) by POSTing the same
  `{"message":{"data":base64(payload)}}` envelope that a Pub/Sub push subscription would — so
  TeslaMate can use the websocket as its streaming source without any cloud dependency. stdlib-only
  glue that tails the logger output; isolated from the telemetry path.

## 0.2.1

### 🔒 Security
- **Dashboard XSS hardening**: HTML-escape every telemetry-derived value rendered in the dashboard
  (VIN, field names/values, "Other signals", client version, namespace, cert string), and validate
  the VIN server-side against the standard 17-char format before use. Defense-in-depth — the data
  arrives over authenticated mTLS, but values are now never trusted as markup.

## 0.2.0

### ✨ New Features
- **Telemetry dashboard (ingress panel)**: a built-in web page in the HA sidebar showing the
  latest live telemetry per vehicle — battery (with charging trend + SoC sparkline), speed,
  gear, odometer, and a location mini-map — plus stream health (records/min, total records,
  last-seen, online status, TLS cert expiry, add-on uptime, telemetry client version). It also
  renders any extra telemetry fields you add to the config automatically.
- Dashboard is read-only and isolated from the telemetry path (it tails a copy of the logger
  output via `tee`), so it can never disrupt the vehicle stream.

## 0.1.2

### 🐛 Bug Fixes
- **Clearer NPM permissions error**: if the configured NPM account can see no certificates
  (non-admin users only see their own), the log now says so explicitly instead of the misleading
  "no certificate found for domain".

## 0.1.1

### 🐛 Bug Fixes
- **Case-insensitive certificate matching**: resolve the NPM certificate by domain regardless of
  the case typed in `npm_cert_domain` (Let's Encrypt/NPM store domains lowercase).

## 0.1.0

### ✨ Initial release
- Runs Tesla's `fleet-telemetry` server (pinned upstream image `tesla/fleet-telemetry:v0.9.0`,
  amd64) inside Home Assistant.
- All server options exposed on the Configuration page: log level, namespace, reliable ack, rate
  limiting, and Prometheus metrics.
- **First-class backends:** Logger (stdout), MQTT (auto-discovers the Home Assistant Mosquitto
  broker), and Google Pub/Sub (service-account JSON paste; topics auto-created).
- **`extra_config_json`** escape hatch deep-merges over the generated config for advanced backends
  (Kafka, Kinesis, ZMQ, custom `records` routing, `tls.ca_file`, …).
- **NGINX Proxy Manager TLS integration:** fetches the Let's Encrypt certificate for your
  telemetry hostname from the NPM API on startup and re-pulls every `cert_refresh_hours`,
  restarting the server only when the certificate changes.
- Supervised server process: the add-on exits (so Supervisor restarts it) if `fleet-telemetry`
  dies, and handles `SIGTERM` for clean shutdown.
- Full setup guide in `DOCS.md` covering Tesla developer setup, public-key hosting, the required
  NPM passthrough Stream, per-backend configuration, vehicle `fleet_telemetry_config`, and
  troubleshooting.
