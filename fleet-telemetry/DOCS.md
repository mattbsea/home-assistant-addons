# Tesla Fleet Telemetry

Run Tesla's [`fleet-telemetry`](https://github.com/teslamotors/fleet-telemetry) server inside
Home Assistant. Vehicles stream high-frequency telemetry directly to your server over an
encrypted, mutually-authenticated WebSocket; the server fans those records out to a **Logger**
(stdout), an **MQTT** broker, and/or **Google Pub/Sub**.

**This add-on has no Configuration page.** Everything is configured through the built-in **setup
wizard** — open the add-on from the Home Assistant sidebar and the wizard launches automatically.
It generates your signing keypair, hosts the public key, registers your Tesla partner account,
fetches your TLS certificate, and sends the streaming config to your vehicle. All settings are
written to a single local file, `/data/wizard-config.json`.

---

## How it works (read this first)

```
                      ┌─ HTTPS :443  ─ NPM Proxy Host ─▶ add-on :8100  (serves the public key)
public domain ────────┤
(e.g. fleet.x.org)    └─ TCP  :<port> ─ NPM Stream ────▶ add-on :4443  (mTLS telemetry)

Tesla vehicle ──WSS / mTLS──▶ NPM Stream (TCP passthrough) ──▶ fleet-telemetry add-on
                                                                  (terminates TLS + mTLS itself)
                                          ┌───────────────────┬───────────────┴──────────────┐
                                     logger (stdout)       MQTT broker                 Google Pub/Sub
```

> **⚠️ Telemetry is mTLS-only and the server terminates TLS itself.**
> Your telemetry endpoint **must be a Layer-4 TCP passthrough** — in NGINX Proxy Manager a
> **Stream**, not a Proxy Host. A proxy that terminated TLS would lose the vehicle's
> client-certificate identity and the handshake would fail. The TLS certificate therefore lives
> **with this add-on**, which fetches it from NPM's API.
>
> Because the **telemetry port is configurable** (it need not be 443), the *same domain* can serve
> both: an ordinary HTTPS **Proxy Host on :443** for the public key, and a **Stream** on your
> chosen telemetry port. You may also use two separate sub-domains.
>
> You do **not** manage the vehicle's client CA — Tesla's production CA is built into the server.

---

## Before you start

- A **Tesla developer app** at <https://developer.tesla.com> with the `vehicle_device_data` and
  `vehicle_location` scopes. Note its **Client ID** and **Client Secret**. Register a **redirect
  URI** (e.g. `https://<your-domain>/callback`) for the login step.
- A **public domain** pointing at your home IP (e.g. `fleet.example.org`).
- **NGINX Proxy Manager** running, reachable on its admin API, able to issue Let's Encrypt certs.
- **Router port-forwards** to NPM: `443` (public key + LE challenge) and your chosen **telemetry
  port** (default `4443`).

The wizard does the rest — you don't run any `openssl` or `curl` commands by hand.

---

## The wizard, step by step

1. **Welcome** — choose new setup or TeslaMate migration.
2. **Prerequisites** — the checklist above.
3. **Tesla app** — paste Client ID + Client Secret, pick your region (NA/EU/CN).
4. **NGINX Proxy Manager** — admin URL, email, password, and the **Home Assistant host IP** that
   NPM forwards to (the add-on can't detect this itself — use the same IP your Stream targets).
5. **Generate signing key** — the add-on creates the EC key pair (`/data/keys/`). The private key
   never leaves the add-on.
6. **Public-key domain** — enter your domain; the add-on **auto-creates an NPM proxy host**
   (HTTPS :443 + Let's Encrypt) that serves the public key at the `.well-known` path. DNS for the
   domain must already point at NPM for the certificate challenge to succeed.
7. **Verify public key** — confirms the key is reachable from the internet.
8. **Register partner** — the add-on registers your domain with Tesla automatically.
9. **Telemetry stream** — confirm the telemetry domain + port, then create the NPM **Stream**
   (TCP passthrough → add-on `:4443`). Do **not** enable SSL termination on the Stream.
10. **Verify certificate** — the add-on fetches the telemetry cert from NPM; confirm it loaded.
11. **Tesla account login** — generate the login link, sign in, and paste back the redirect URL
    (containing `?code=…`). The add-on exchanges it for a refresh token, stored locally.
12. **Backends & tuning** — pick Logger / MQTT / Pub/Sub and adjust log level, namespace, etc.
13. **Configure your vehicle** — sends the signed `fleet_telemetry_config` to your car(s).
14. **TeslaMate** (TeslaMate paths only) — choose the shim or the streaming bridge.
15. **Verification** — polls the cert and incoming records until your car starts streaming.
16. **Done** — summary.

The wizard writes each step's settings to `/data/wizard-config.json` immediately. The add-on
watches that file and (re)starts the telemetry server, shim and bridge automatically — you never
need to restart the add-on.

---

## Backends

At least one backend is always active; if none are selected the Logger is used.

- **Logger** — records serialized to the add-on log. Powers the dashboard and the TeslaMate shim,
  so keep it on if you want those.
- **MQTT** — leave the broker blank to auto-discover the Home Assistant Mosquitto broker. With
  **Create Home Assistant entities** on (the default), the add-on also publishes MQTT discovery, and
  Home Assistant creates a device named after your car with a sensor, binary sensor or tracker for each
  requested field (entity IDs `<car name>_telemetry_<field>`). With **Add controls in Home Assistant**
  on, the device also gets the Tesla Fleet integration's controls (lock, climate, charging, trunks,
  heaters, sentry, Homelink, software update). Controls need the `vehicle_cmds` and
  `vehicle_charging_cmds` scopes: enable them for your app on developer.tesla.com and log in again in
  the Tesla login step. The **Last command** sensor shows each command's outcome.
- **Google Pub/Sub** — paste the service-account JSON (stored at `/data/gcp-credentials.json`,
  mode 600). The account needs **Pub/Sub Editor** (`roles/pubsub.editor`); topics
  (`<namespace>_V`, `<namespace>_connectivity`, …) are auto-created on startup.

**Advanced escape hatch:** the *Backends & tuning* step's `extra_config_json` is deep-merged over
the generated `fleet-telemetry` config, for backends not exposed in the UI (Kafka, Kinesis, ZMQ,
custom `records` routing, `tls.ca_file`, …).

---

## Feeding TeslaMate (self-hosted, no Google Pub/Sub)

The add-on can feed TeslaMate without Google Pub/Sub:

- **Fleet-API shim** — point TeslaMate at `http://<ha-host>:8085` (`TESLA_API_HOST`) and set
  `use_streaming_api = false` per car. Vehicle data is assembled from the live telemetry stream.
- **Streaming bridge** — enable the bundled websocket server (port `8081`) in the TeslaMate step,
  or set an external websocket URL. Then point TeslaMate at it
  (`TESLA_WSS_HOST=wss://<your-ws-domain>`, `TESLA_WSS_USE_VIN=true`).

---

## Dashboard

The add-on adds a **Tesla Telemetry** panel to the sidebar (ingress). It shows, per vehicle, the
latest battery/charging, speed, gear, odometer and a location mini-map, plus stream health
(records/min, total, last-seen, TLS expiry, uptime). It's read-only and isolated from the
telemetry path. The Logger backend feeds it, so keep Logger on for a populated panel.

Rows stay hidden until the car actually emits a value, so fields your car or firmware doesn't
support simply don't appear.

### Newer fields and firmware

| Field (proto) | Dashboard row | Needs |
|---------------|---------------|-------|
| `GpsAccuracyMeters`, `GradeEstimatePercent`, `NominalFullPackEnergyKwh`, `BrickSocMinPercent`, `LifetimeEnergyChargedKwh`, `MaxSpeedToReachDestinationMph`, `SoftwareUpdateAvailable`, `SoftwareUpdateInProgress` (260-267) | Drive, Battery, Navigation, Vehicle | firmware 2026.32+ |
| `RemoteStartActive` (268) | Vehicle → Remote start active | firmware 2026.32+ |
| `AccessoryRail`, `PowerTransferStatus`, `AutomaticEmergencyBrakingState`, `RollingResistanceCoefficient`, `LifetimeDcChargeEnergyKwh` (272-276) | Vehicle → Accessory rail; Charging → Power transfer; Drive → Emergency braking (AEB) and Rolling resistance; Battery → Lifetime DC fast-charged | firmware 2026.32.300 or 2026.38.6 |
| `SelfDrivingMilesSinceReset`, `MilesSinceReset` (259, 258) | Self-driving tile | HW4 car, firmware 2025.44.25.5+ |
| `SelfDrivingSoftwareVersion` (278) | Self-driving → Self-driving software | proto says firmware 2026.44.3; a 2026.38.6 car may not send it |
| `DiStatorTempF`/`R`, `DiHeatsinkTF`/`TR`, `DiInverterTF`/`TR`, `DiMotorCurrentF`/`R`, `DiTorqueActualF`/`R` | Drive units tile (front and rear) | firmware 2024.26+; 2-motor cars. `REL`/`RER` (3-motor) are not requested |

The Semi-only fields (269-271, 277, 279, 280) are not requested. `DiStatorTempR`, `DiHeatsinkTR` and
`DiMotorCurrentR` are the original enum entries (18, 15, 20). The 135-167 block does not repeat
those rear names; its rear-left / rear-right names are the 3-motor corners and are not requested.

When the add-on's requested-field list changes (every upgrade that adds fields), it re-sends the
signed `fleet_telemetry_config` to your car(s) once automatically; there is nothing to click.

**Fields Tesla does not accept yet.** Tesla's Fleet API validates the whole config and answers HTTP 400
`Unknown field <Name>` when a field is newer than the car's firmware (for example `AccessoryRail`,
272, on firmware 2026.38.5). The add-on then drops that field and sends again, one field at a time (at
most 20 per send), so the fields Tesla does accept (such as `RemoteStartActive`, and the self-driving
counters with their `minimum_delta`) still take effect. Nothing is dropped for any other error (a
different 400, 401, 403, 5xx, a network problem): such a send is inert, the car keeps its previous
config, and the add-on retries it hourly.

- The log says which fields Tesla rejected (`[sendconfig] Tesla does not know field X yet ...`) and, once
  the send works, how many fields were sent, which were not supported, and the list of fields sent.
- The dashboard shows a **Not yet supported by Tesla** card listing them, with the firmware note. Their
  rows stay hidden, as for any field the car has not sent. `SelfDrivingSoftwareVersion` on firmware
  older than 2026.44.3 is expected on that card. That is not a fault.
- They are offered to Tesla again in full **once a day and after an add-on update**, so they turn on by
  themselves when your car's firmware (or Tesla's API) catches up. The fields never trigger a re-send on
  their own: a normal restart does not push the config again.
- State lives in `/data/shim-state.json` (`telemetry_unsupported`, `telemetry_fields_hash`).

### Self-driving (FSD) data, and how "in use" is inferred

Tesla's telemetry has **no "FSD engaged" field**. The Self-driving tile shows what exists:

- **Self-driving miles** and **Total miles (since reset)** — the `SelfDrivingMilesSinceReset` and
  `MilesSinceReset` counters, and the **Self-driving share (since reset)** (self-driving ÷ total, shown
  only when both are present, the total is above zero and the self-driving count isn't larger than the
  total). Nothing documents what resets these counters, so read the share as "since the last reset", not
  lifetime.
- **Self-driving share since tracking began** — the same share, but measured only over the miles driven
  since the **earliest reading the add-on has**, so it does not depend on when the car last reset its
  counters. Beside it: **Self-driving miles gained**, **Total miles gained** and **Tracking since** (the
  baseline's date). Both shares are shown to two decimals (rounded half up, so 97 shows as `97.00`).
  - *Baseline.* Per vehicle, the first pair of counters the add-on has: it is looked up in the
    persistent record log (`/data/telemetry-log.jsonl` and its gzip rotations, oldest first; the first
    record carrying both counters wins, the files are streamed line by line, malformed lines are skipped),
    and if the log has none, the first live reading is used. The source, timestamp and values are logged
    once, and the baseline is stored in `/data/shim-state.json` (`sd_baselines`, keyed by VIN), so it
    survives restarts and updates. A buffered resend (`IsResend`) never sets or moves it, and a repeated
    value changes nothing.
  - *Share.* `(self-driving now − self-driving at baseline) ÷ (total now − total at baseline) × 100`.
    The counters move in whole miles, so until the car has driven **1 mile** since the baseline the row
    reads "n/a until the car has driven 1 mile". If the gained self-driving miles exceed the gained
    total miles the counters are inconsistent and no share is shown.
  - *Zero and invalid readings.* A `(0, 0)` counter pair, and any non-finite or negative value, is not a
    reading: it never seeds the baseline, never re-anchors it, and is skipped when the record log is
    searched for a seed. A transient zero pair from the car is therefore ignored.
  - *Counter reset.* If either counter drops below its baseline value the car may have reset it, but a
    single low reading is not enough: the drop becomes a **pending reset candidate**, the old baseline
    keeps being used, no negative gain is shown, and the tile adds a short "possible counter reset" note
    (`reset_pending: true` in `/api/state`). The reset is confirmed only after a **second consecutive
    reading is also below the baseline**, at which point the baseline re-anchors at the first lower
    reading (the time and reason are kept, a small note appears in the tile, and the share is measured
    from there). If a reading at or above the baseline arrives in between, the counters came back, the
    candidate is discarded and the original baseline kept. No negative or nonsense share is ever shown.
- **In use (inferred)** — "yes" when the self-driving counter **rose within the last 3 minutes while
  the car is moving** (gear D/R/N and speed above zero), "no" otherwise. It is hidden if the car
  never reports the counter. A counter reset (the value goes down), a repeated value or a buffered
  resend never counts as engagement.
- **Cruise set speed** and **follow distance** (`CruiseSetSpeed`, `CruiseFollowDistance`) — shown for
  context. They are shared with ordinary adaptive cruise / Autopilot, so they do not by themselves
  mean FSD, and the speed is shown in whatever unit the car reports.
- **Self-driving software** (`SelfDrivingSoftwareVersion`, field 278) — the FSD software version
  string, sampled on change every 300 s. Tesla's proto says this field starts in firmware 2026.44.3,
  so a car on 2026.38.6 may never send it. The row stays hidden until a value arrives, and if Tesla's
  API answers `Unknown field` the add-on drops just that field. On firmware older than 2026.44.3 the
  field is expected to appear under **Not yet supported by Tesla**. That is not a fault.

Limits, honestly: the counters are requested with `minimum_delta` 1 (Tesla requires at least 1 for
the self-driving counter), so they only update every whole mile. Detection therefore **lags
engagement by about a mile** (roughly a minute at highway speed), **lingers up to 3 minutes** after
you take over while still moving, and can read "no" in slow traffic (under about 20 mph a mile takes
longer than the window). It only works on HW4 cars with firmware 2025.44.25.5 or later. It is an
inference from mileage, not a direct signal. The same values are in `/api/state` (`self_driving`
object per vehicle, with the new share under `since_tracking`, and the raw fields) and in the raw Logger/MQTT/Pub/Sub output; they are not part
of the TeslaMate-compatible output because TeslaMate has no matching field.

### Drive units (2-motor)

The Drive units tile is the front and rear motors of a 2-motor car (Model Y):

| Row | Field | Unit |
|-----|-------|------|
| Stator temp | `DiStatorTempF`, `DiStatorTempR` | °C (the °F toggle converts it) |
| Heatsink | `DiHeatsinkTF`, `DiHeatsinkTR` | °C |
| Inverter | `DiInverterTF`, `DiInverterTR` | °C (inverter outlet temperature) |
| Motor current | `DiMotorCurrentF`, `DiMotorCurrentR` | A |
| Torque | `DiTorqueActualF`, `DiTorqueActualR` | Nm, axle torque as reported |

Temps and current are sampled every 60 s and only sent when they move by at least 1 (degree or amp),
with a 10-minute heartbeat. Torque is sampled every 30 s and only sent when it moves by at least 5 Nm.
The `REL` / `RER` fields (rear-left and rear-right on a 3-motor car) are not requested.

---

## Where things are stored

| Path | Contents |
|------|----------|
| `/data/wizard-config.json` | All settings (mode 600; holds secrets). The source of truth. |
| `/data/wizard-state.json` | Wizard UI progress only. |
| `/data/keys/private-key.pem` / `public-key.pem` | The generated EC keypair (private key mode 600). |
| `/data/certs/server.{crt,key}` | TLS cert fetched from NPM. |
| `/data/config.json` | The native `fleet-telemetry` config, regenerated from the settings file. |
| `/data/shim-state.json` | TeslaMate shim snapshot. |

---

## Verification

1. **Add-on log** — with Logger on you should see incoming records as JSON once a car connects.
2. **Dashboard** — vehicles and a rising record count appear within a few minutes of the car waking.
3. **MQTT** — subscribe to `<topic_base>/#`; **Pub/Sub** — confirm the `<namespace>_V` topic fills.
4. **Metrics** — if enabled, Prometheus metrics are on port `9090`.

---

## Troubleshooting

| Symptom | Likely cause / fix |
|---------|--------------------|
| Wizard says the certificate request failed at step 6 | DNS for the domain isn't pointing at NPM yet, or ports 80/443 don't reach NPM. The Let's Encrypt HTTP-01 challenge needs both. |
| Step 4 / cert fetch: *"the NPM account can see 0 certificates"* | The NPM login is a non-admin user; it only sees certs it owns. Use an NPM administrator account. |
| Step 8 partner registration fails | Wrong Client ID/Secret, wrong region, or the public key isn't reachable yet (do step 7 first). |
| Step 11 login fails | The redirect URI you used isn't registered in your Tesla app, or the pasted URL didn't contain a `code`. |
| Vehicle never connects / TLS handshake errors | The telemetry endpoint is a Proxy Host (terminating TLS) instead of a **Stream**. Also verify DNS and the telemetry-port forward. |
| Step 13 says "No VINs in shim state" | Wait a minute after the server starts so the shim can prime from the Fleet API, then retry. |
| Telemetry server "deferred until a certificate is available" in the log | Finish the NPM cert steps; once a cert is fetched the server starts automatically (no add-on restart needed). |
| Pub/Sub panic on startup | Service account lacks `roles/pubsub.editor`, or the project ID is wrong. |

The setup wizard is always reachable from the **Setup Guide** link in the dashboard header if you
need to revisit a step.
