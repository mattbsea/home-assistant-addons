"""Home Assistant MQTT discovery for the fleet-telemetry MQTT backend.

The upstream ``fleet-telemetry`` binary already publishes every field to
``<topic_base>/<VIN>/v/<Field>`` (JSON-encoded value) and connectivity to
``<topic_base>/<VIN>/connectivity`` when the MQTT backend is on. It does not tell Home Assistant
what those topics are. This module does: for each vehicle the Store has seen, it publishes one
retained discovery config per known field under ``<discovery_prefix>/<component>/<node>/<key>/config``,
so Home Assistant creates a "<car name> Telemetry" device with sensors, binary sensors and device
trackers that read the binary's topics directly. This module never republishes values itself.

Everything here is best-effort: a broker problem must never take down the dashboard, the shim or
the TeslaMate stream.
"""
import json
import os
import re
import threading
import time
import urllib.request

import queue

import fields
from app.sinks import ha_controls

DEFAULT_DISCOVERY_PREFIX = "homeassistant"
NAME_WAIT_SECS = 600   # wait this long for the car's own name before falling back to its VIN
ADDON_STATUS_SUFFIX = "_addon/status"   # <topic_base>/_addon/status: online/offline (LWT)

# --- value templates -----------------------------------------------------------------------------
# Tesla may send a number as 12.3 or "12.3" depending on firmware, and an invalid value as null, so
# numbers go through float(none): a non-number renders "None", which MQTT sensors treat as unknown.
NUM = "{{ value_json | float(none) }}"
BOOL = "{{ 'ON' if (value_json | string | lower) in ('true', '1') else 'OFF' }}"
BOOL_INV = "{{ 'OFF' if (value_json | string | lower) in ('true', '1') else 'ON' }}"


def enum_tpl(prefix):
    """Strip Tesla's enum prefix ('DetailedChargeStateCharging' -> 'Charging'); null -> unknown."""
    return ("{{ none if value_json is none else "
            "(value_json | string | regex_replace('^" + prefix + "', '')) }}")


def window_tpl():
    """WindowState enum -> open unless it is exactly closed."""
    return ("{{ 'OFF' if (value_json | string | regex_replace('^WindowState', '')) == 'Closed' "
            "else 'ON' }}")


def door_tpl(key):
    return "{{ 'ON' if value_json." + key + " else 'OFF' }}"


LOCATION_ATTRS = ("{{ {'latitude': value_json.latitude, 'longitude': value_json.longitude, "
                  "'gps_accuracy': 0} | tojson }}")


# --- entity table --------------------------------------------------------------------------------
# key -> dict(component, field, name, + Home Assistant discovery keys). `field` is the telemetry
# field whose topic the entity reads; it defaults to the key. Units are what the car sends (Tesla
# reports distance in miles, speed in mph, temperatures in °C, tire pressure in bar); Home Assistant
# converts them to the user's unit system because each has a device_class.
# Decimals Home Assistant shows, by unit (it applies them after converting to the user's units).
PRECISION = {"%": 0, "mi": 1, "mph": 0, "°C": 1, "bar": 1, "kWh": 1, "kW": 1, "V": 0, "A": 0,
             "h": 1, "min": 0, "°": 0, "m": 0, "N·m": 0}


def _flush_print(msg):
    print(msg, flush=True)


def _s(name, unit=None, dc=None, sc="measurement", tpl=NUM, **kw):
    d = {"component": "sensor", "name": name, "value_template": tpl}
    if unit:
        d["unit_of_measurement"] = unit
        if unit in PRECISION:
            d["suggested_display_precision"] = PRECISION[unit]
    if dc:
        d["device_class"] = dc
    if sc:
        d["state_class"] = sc
    d.update(kw)
    return d


def _txt(name, tpl="{{ value_json }}", **kw):
    return {"component": "sensor", "name": name, "value_template": tpl, **kw}


def _b(name, dc=None, tpl=BOOL, **kw):
    d = {"component": "binary_sensor", "name": name, "value_template": tpl}
    if dc:
        d["device_class"] = dc
    d.update(kw)
    return d


DIAG = {"entity_category": "diagnostic"}

ENTITIES = {
    # Drive & location
    "Location":         {"component": "device_tracker", "name": "Location",
                         "json_attributes_template": LOCATION_ATTRS, "icon": "mdi:car"},
    "VehicleSpeed":     _s("Speed", "mph", "speed"),
    "GpsHeading":       _s("Heading", "°", icon="mdi:compass"),
    "Gear":             _txt("Gear", enum_tpl("ShiftState"), icon="mdi:car-shift-pattern"),
    "Odometer":         _s("Odometer", "mi", "distance", "total_increasing",
                           suggested_display_precision=0),
    "GpsAccuracyMeters": _s("GPS accuracy", "m", "distance", **DIAG),
    "GradeEstimatePercent": _s("Road grade", "%", icon="mdi:slope-uphill"),
    "CruiseSetSpeed":   _s("Cruise set speed", "mph", "speed"),
    "CruiseFollowDistance": _txt("Cruise follow distance", enum_tpl("FollowDistance")),
    "SelfDrivingMilesSinceReset": _s("Self-driving miles", "mi", "distance", "total_increasing"),
    "MilesSinceReset":  _s("Miles since reset", "mi", "distance", "total_increasing"),
    "SelfDrivingSoftwareVersion": _txt("Self-driving software version", **DIAG),
    "AutomaticEmergencyBrakingState": _txt("Emergency braking state",
                                           enum_tpl("AutomaticEmergencyBrakingState"), **DIAG),
    "RollingResistanceCoefficient": _s("Rolling resistance coefficient", suggested_display_precision=4, **DIAG),
    "DiStatorTempF":    _s("Front stator temperature", "°C", "temperature", **DIAG),
    "DiStatorTempR":    _s("Rear stator temperature", "°C", "temperature", **DIAG),
    "DiHeatsinkTF":     _s("Front heatsink temperature", "°C", "temperature", **DIAG),
    "DiHeatsinkTR":     _s("Rear heatsink temperature", "°C", "temperature", **DIAG),
    "DiInverterTF":     _s("Front inverter temperature", "°C", "temperature", **DIAG),
    "DiInverterTR":     _s("Rear inverter temperature", "°C", "temperature", **DIAG),
    "DiMotorCurrentF":  _s("Front motor current", "A", "current", **DIAG),
    "DiMotorCurrentR":  _s("Rear motor current", "A", "current", **DIAG),
    "DiTorqueActualF":  _s("Front axle torque", "N·m", icon="mdi:engine", **DIAG),
    "DiTorqueActualR":  _s("Rear axle torque", "N·m", icon="mdi:engine", **DIAG),
    # Battery & charging
    "Soc":              _s("State of charge", "%", "battery"),
    "BatteryLevel":     _s("Battery level", "%", "battery"),
    "EnergyRemaining":  _s("Energy remaining", "kWh", "energy_storage"),
    "RatedRange":       _s("Rated range", "mi", "distance"),
    "EstBatteryRange":  _s("Estimated range", "mi", "distance"),
    "IdealBatteryRange": _s("Ideal range", "mi", "distance"),
    "PackVoltage":      _s("Pack voltage", "V", "voltage", **DIAG),
    "PackCurrent":      _s("Pack current", "A", "current", **DIAG),
    "DetailedChargeState": _txt("Charge state", enum_tpl("DetailedChargeState"),
                                icon="mdi:ev-station"),
    "ACChargingPower":  _s("AC charging power", "kW", "power"),
    "DCChargingPower":  _s("DC charging power", "kW", "power"),
    "ACChargingEnergyIn": _s("AC charging energy in", "kWh", "energy", "total_increasing"),
    "DCChargingEnergyIn": _s("DC charging energy in", "kWh", "energy", "total_increasing"),
    "ChargeAmps":       _s("Charge current", "A", "current"),
    "ChargerVoltage":   _s("Charger voltage", "V", "voltage", eff=True),
    "ChargeRateMilePerHour": _s("Charge rate", "mph", "speed", icon="mdi:speedometer"),
    "ChargerPhases":    _s("Charger phases", **DIAG),
    "ChargeLimitSoc":   _s("Charge limit", "%", "battery", sc=None),
    "TimeToFullCharge": _s("Time to full charge", "h", "duration"),
    "ChargingCableType": _txt("Charging cable", enum_tpl("CableType"), **DIAG),
    "FastChargerPresent": _b("Fast charger connected", "plug"),
    "FastChargerType":  _txt("Fast charger type", enum_tpl("FastChargerType"), **DIAG),
    "ChargeCurrentRequest": _s("Charge current request", "A", "current"),
    "ChargeCurrentRequestMax": _s("Charge current request max", "A", "current", **DIAG),
    "ChargePortDoorOpen": _b("Charge port door", "door"),
    "ChargePortLatch":  _txt("Charge port latch", enum_tpl("ChargePortLatch")),
    "BatteryHeaterOn":  _b("Battery heater", "heat"),
    "NotEnoughPowerToHeat": _b("Not enough power to heat", "problem"),
    "LifetimeEnergyChargedKwh": _s("Lifetime energy charged", "kWh", "energy", "total_increasing"),
    "LifetimeDcChargeEnergyKwh": _s("Lifetime DC charge energy", "kWh", "energy", "total_increasing"),
    "BrickSocMinPercent": _s("Lowest brick charge", "%", "battery", **DIAG),
    "NominalFullPackEnergyKwh": _s("Full pack energy", "kWh", "energy_storage", **DIAG),
    "PowerTransferStatus": _txt("Power transfer status", enum_tpl("PowerTransferStatus")),
    # Climate
    "InsideTemp":       _s("Inside temperature", "°C", "temperature"),
    "OutsideTemp":      _s("Outside temperature", "°C", "temperature"),
    "HvacACEnabled":    _b("A/C", icon="mdi:air-conditioner"),
    "HvacPower":        _txt("HVAC power", enum_tpl("HvacPowerState")),
    "HvacFanStatus":    _s("Fan speed", icon="mdi:fan"),
    "HvacLeftTemperatureRequest": _s("Driver temperature setting", "°C", "temperature"),
    "HvacRightTemperatureRequest": _s("Passenger temperature setting", "°C", "temperature"),
    "ClimateKeeperMode": _txt("Climate keeper", enum_tpl("ClimateKeeperModeState")),
    "CabinOverheatProtectionMode": _txt("Cabin overheat protection",
                                        enum_tpl("CabinOverheatProtectionModeState")),
    "PreconditioningEnabled": _b("Preconditioning", icon="mdi:thermometer-auto"),
    "DefrostMode":      _txt("Defrost", enum_tpl("DefrostModeState")),
    "RearDefrostEnabled": _b("Rear defrost", icon="mdi:car-defrost-rear"),
    # Body & security
    "Locked":           _b("Doors locked", "lock", BOOL_INV),   # lock: on = unlocked
    "SentryMode":       _txt("Sentry mode", enum_tpl("SentryModeState"), icon="mdi:cctv"),
    "FdWindow":         _b("Front driver window", "window", window_tpl()),
    "FpWindow":         _b("Front passenger window", "window", window_tpl()),
    "RdWindow":         _b("Rear driver window", "window", window_tpl()),
    "RpWindow":         _b("Rear passenger window", "window", window_tpl()),
    "VehicleName":      _txt("Vehicle name", **DIAG),
    "RemoteStartActive": _b("Remote start", icon="mdi:car-key"),
    "AccessoryRail":    _txt("Accessory rail", **DIAG),
    # Tires
    "TpmsPressureFl":   _s("Tire pressure front left", "bar", "pressure"),
    "TpmsPressureFr":   _s("Tire pressure front right", "bar", "pressure"),
    "TpmsPressureRl":   _s("Tire pressure rear left", "bar", "pressure"),
    "TpmsPressureRr":   _s("Tire pressure rear right", "bar", "pressure"),
    "TpmsHardWarnings": _txt("Tire hard warnings", **DIAG),
    "TpmsSoftWarnings": _txt("Tire soft warnings", **DIAG),
    # Software
    "Version":          _txt("Software version", **DIAG),
    "SoftwareUpdateVersion": _txt("Software update version", **DIAG),
    "SoftwareUpdateAvailable": _b("Software update available", "update"),
    "SoftwareUpdateInProgress": _b("Software update installing", "running"),
    "SoftwareUpdateDownloadPercentComplete": _s("Software update download", "%", **DIAG),
    "SoftwareUpdateInstallationPercentComplete": _s("Software update install", "%", **DIAG),
    # Navigation
    "DestinationName":  _txt("Destination", icon="mdi:map-marker"),
    "DestinationLocation": {"component": "device_tracker", "name": "Destination location",
                            "json_attributes_template": LOCATION_ATTRS, "icon": "mdi:map-marker"},
    "MilesToArrival":   _s("Distance to arrival", "mi", "distance"),
    "MinutesToArrival": _s("Time to arrival", "min", "duration"),
    "RouteTrafficMinutesDelay": _s("Traffic delay", "min", "duration"),
    "ExpectedEnergyPercentAtTripArrival": _s("Battery at arrival", "%", "battery"),
    "MaxSpeedToReachDestinationMph": _s("Max speed to reach destination", "mph", "speed"),
    "RouteLastUpdated": _txt("Route last updated", **DIAG),
    # Geofence
    "LocatedAtHome":    _b("At home", "presence"),
    "LocatedAtWork":    _b("At work", "presence"),
    "LocatedAtFavorite": _b("At favorite", "presence"),
}

# DoorState is one JSON object; each door and trunk gets its own binary sensor.
for _key, _name, _dc in (("DriverFront", "Front driver door", "door"),
                         ("PassengerFront", "Front passenger door", "door"),
                         ("DriverRear", "Rear driver door", "door"),
                         ("PassengerRear", "Rear passenger door", "door"),
                         ("TrunkFront", "Frunk", "opening"),
                         ("TrunkRear", "Trunk", "opening")):
    ENTITIES[f"DoorState{_key}"] = _b(_name, _dc, door_tpl(_key), field="DoorState")


def _snake(name):
    return re.sub(r"(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])", "_", name).lower()


def _node(vin):
    return f"ft_{re.sub(r'[^A-Za-z0-9_-]', '_', vin).lower()}"


def slug(name):
    s = re.sub(r"[^a-z0-9]+", "_", (name or "").lower()).strip("_")
    return s or "tesla"


def vehicle_name(snapshot, display_name, vin):
    """The car's own name: the VehicleName telemetry field, else the Fleet API display name; None
    while neither is known (the Store reports the VIN itself as the display name until it is)."""
    for n in (snapshot.get("VehicleName"), display_name):
        if isinstance(n, str) and n.strip() and n.strip() != vin:
            return n.strip()
    return None


def device_block(vin, name):
    return {"identifiers": [f"fleet_telemetry_{vin}"],
            "name": name,
            "manufacturer": "Tesla",
            "model": "Fleet Telemetry",
            "serial_number": vin}


def build_discovery(vin, name, *, topic_base="telemetry",
                    discovery_prefix=DEFAULT_DISCOVERY_PREFIX, entity_prefix=None,
                    roster=None, controls=True):
    """Pure: return {discovery_topic: config_dict} for one vehicle named `name`.

    The device takes the car's name, and entity IDs start with "<car name>_telemetry_" (or
    `entity_prefix`), so they never collide with the Tesla Fleet integration's "<car name>_" IDs.
    `roster` limits sensors to the fields actually requested from the car (None = all known). The
    connectivity sensor is always included, and the controls when `controls` is true."""
    node = _node(vin)
    dev = device_block(vin, name)
    entity_prefix = entity_prefix or f"{slug(name)}_telemetry"
    avail = [{"topic": f"{topic_base}/{ADDON_STATUS_SUFFIX}"}]
    out = {}
    for key, spec in ENTITIES.items():
        field = spec.get("field", key)
        if roster is not None and field not in roster:
            continue
        comp = spec["component"]
        cfg = {k: v for k, v in spec.items() if k not in ("component", "field", "eff")}
        topic = f"{topic_base}/{vin}/{'eff' if spec.get('eff') else 'v'}/{field}"
        if comp == "device_tracker":
            cfg["json_attributes_topic"] = topic
            cfg["source_type"] = "gps"
        else:
            cfg["state_topic"] = topic
        cfg.update({
            "unique_id": f"{node}_{_snake(key)}",
            "default_entity_id": f"{comp}.{entity_prefix}_{_snake(key)}",
            "device": dev,
            "availability": avail,
        })
        out[f"{discovery_prefix}/{comp}/{node}/{_snake(key)}/config"] = cfg
    out[f"{discovery_prefix}/binary_sensor/{node}/connected/config"] = {
        "name": "Telemetry connected",
        "device_class": "connectivity",
        "state_topic": f"{topic_base}/{vin}/connectivity",
        "value_template": "{{ 'ON' if value_json.Status == 'CONNECTED' else 'OFF' }}",
        "json_attributes_topic": f"{topic_base}/{vin}/connectivity",
        "unique_id": f"{node}_connected",
        "default_entity_id": f"binary_sensor.{entity_prefix}_connected",
        "device": dev,
        "availability": avail,
        "entity_category": "diagnostic",
    }
    if controls:
        out.update(ha_controls.build_controls(
            vin, topic_base=topic_base, node=node, dev=dev, avail=avail,
            discovery_prefix=discovery_prefix,
            entity_id=lambda comp, key: f"{comp}.{entity_prefix}_{key}",
            uid=lambda key: f"{node}_ctl_{key}"))
    return out


HEATER_FIELDS = ("SeatHeaterLeft", "SeatHeaterRight", "HvacSteeringWheelHeatLevel")


def effective_heat(level, hvac):
    """The heat level a seat or wheel heater is really at. The car keeps sending the last chosen
    level while climate is off, but the heaters only run with climate on, so report 0 then.
    `level` and `hvac` are the decoded JSON values of the field and of HvacPower (None = unknown)."""
    if level is None:
        return None
    off = isinstance(hvac, str) and fields.strip_state(hvac) in ("Off", "HvacPowerStateOff")
    return 0 if off else level


def effective_charger_voltage(volts, charge_state):
    """Charger voltage as it really is. Unplugged, the charge port's sensor rests at a volt or two
    and the car sends that; report 0 while the charge state is Disconnected."""
    if volts is None:
        return None
    unplugged = isinstance(charge_state, str) and fields.strip_state(charge_state) in (
        "Disconnected", "DetailedChargeStateDisconnected")
    return 0 if unplugged else volts


# field -> (field it depends on, function(value, dependency value)); republished under eff/
DERIVED = {**{f: ("HvacPower", effective_heat) for f in HEATER_FIELDS},
           "ChargerVoltage": ("DetailedChargeState", effective_charger_voltage)}
WATCHED = tuple(sorted(set(DERIVED) | {dep for dep, _fn in DERIVED.values()}))


def software_payload(snapshot):
    """{installed_version, latest_version} for the update entity, or None before the car reports its
    version. With no update waiting, latest equals installed (Home Assistant shows "up to date")."""
    def first(v):
        s = fields.strip_state(v) if isinstance(v, str) else None
        return s.split()[0] if s and s.split() else None
    installed = first(snapshot.get("Version"))
    if not installed:
        return None
    return {"installed_version": installed,
            "latest_version": first(snapshot.get("SoftwareUpdateVersion")) or installed}


def removed_topics(previous, current):
    """Discovery topics announced before but not now (a field was dropped from the roster)."""
    return sorted(set(previous) - set(current))


# --- broker settings -----------------------------------------------------------------------------
def _parse_broker(s):
    host, _, port = (s or "").rpartition(":")
    if not host:
        return s, 1883
    try:
        return host, int(port)
    except ValueError:
        return s, 1883


def supervisor_mqtt(token=None, url="http://supervisor/services/mqtt", opener=urllib.request.urlopen):
    """The Home Assistant Mosquitto add-on's host/port/credentials from Supervisor, or None."""
    token = token or os.environ.get("SUPERVISOR_TOKEN")
    if not token:
        return None
    try:
        req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
        with opener(req, timeout=10) as resp:
            data = json.load(resp).get("data") or {}
        if not data.get("host"):
            return None
        return {"host": data["host"], "port": int(data.get("port") or 1883),
                "username": data.get("username") or "", "password": data.get("password") or ""}
    except Exception:
        return None


def broker_settings(mqtt_cfg, discover=supervisor_mqtt):
    """Resolve the broker the same way run.sh does: explicit broker, else Supervisor's Mosquitto."""
    if mqtt_cfg.get("broker"):
        host, port = _parse_broker(mqtt_cfg["broker"])
        return {"host": host, "port": port, "username": mqtt_cfg.get("username") or "",
                "password": mqtt_cfg.get("password") or ""}
    return discover()


# --- publisher -----------------------------------------------------------------------------------
class DiscoveryPublisher:
    """Background thread: keeps discovery configs in step with the config file and the Store.

    Every `interval` seconds it reloads the wizard config. When the MQTT backend and HA discovery
    are both on, it connects (once), and (re)announces any vehicle whose discovery set changed, after
    a reconnect, or after Home Assistant restarts (homeassistant/status -> online). When either is
    turned off it disconnects; it leaves retained configs in place so a brief toggle does not
    delete entities and their history."""

    def __init__(self, store, load_config, *, client_factory=None, interval=60, log=_flush_print,
                 discover=supervisor_mqtt, roster_fn=None, commands=None, clock=time.time):
        self.store = store
        self.load_config = load_config
        self.client_factory = client_factory or _paho_client
        self.interval = interval
        self.log = log
        self.discover = discover
        self.roster_fn = roster_fn or (lambda cfg: None)
        self._client = None
        self._client_key = None
        self._connected = False
        self._announced = {}          # vin -> {topic: payload}
        self._lock = threading.Lock()
        self.commands = commands      # app.control.commands.CommandClient, or None (no controls)
        self.clock = clock
        self._first_seen = {}         # vin -> epoch first seen without a name
        self._software = {}           # vin -> last published software payload
        self._cmd_queue = queue.Queue()
        self._controls_on = False
        self._topic_base = "telemetry"
        self._worker = None
        self._heat = {}               # vin -> {field: decoded value} for HvacPower + heater fields
        self._heat_sent = {}          # vin -> {field: last published effective payload}

    # paho callbacks ---------------------------------------------------------------------------
    def _on_connect(self, client, _userdata, _flags, rc, *_):
        ok = (rc == 0) or (getattr(rc, "value", None) == 0) or (str(rc) == "Success")
        self._connected = ok
        if not ok:
            self.log(f"[ha-mqtt] connect refused: {rc}")
            return
        with self._lock:
            self._announced.clear()            # republish everything after any (re)connect
            self._software.clear()
            self._heat_sent.clear()
        client.publish(self._status_topic, "online", qos=1, retain=True)
        client.subscribe(f"{self._prefix}/status")
        client.subscribe(f"{self._topic_base}/+/cmd/+")
        for f in WATCHED:
            client.subscribe(f"{self._topic_base}/+/v/{f}")
        self.log("[ha-mqtt] connected; discovery will be (re)published")

    def _on_disconnect(self, *_a, **_k):
        self._connected = False

    def _on_message(self, _client, _userdata, msg):
        if msg.topic == f"{self._prefix}/status" and msg.payload in (b"online", "online"):
            with self._lock:
                self._announced.clear()        # HA restarted: announce again on the next tick
            return
        parts = msg.topic.split("/")
        base_len = len(self._topic_base.split("/"))
        if (len(parts) == base_len + 3 and parts[base_len + 1] == "v"
                and "/".join(parts[:base_len]) == self._topic_base):
            self._on_heat_field(parts[base_len], parts[base_len + 2], msg.payload)
            return
        if (len(parts) == base_len + 3 and parts[base_len + 1] == "cmd"
                and "/".join(parts[:base_len]) == self._topic_base):
            if getattr(msg, "retain", False):
                return                         # never replay a stale retained command
            payload = msg.payload.decode("utf-8", "replace") if isinstance(msg.payload, bytes) else str(msg.payload)
            self._cmd_queue.put((parts[base_len], parts[base_len + 2], payload))

    def _on_heat_field(self, vin, field, payload):
        """Cache the watched fields and republish each derived field's effective value under eff/."""
        if field not in WATCHED:
            return
        try:
            raw = payload.decode("utf-8", "replace") if isinstance(payload, bytes) else str(payload)
            value = json.loads(raw) if raw else None
        except ValueError:
            value = None
        with self._lock:
            cache = self._heat.setdefault(vin, {})
            cache[field] = value
            sent = self._heat_sent.setdefault(vin, {})
            out = []
            for f, (dep, fn) in DERIVED.items():
                if f not in cache:
                    continue
                eff = json.dumps(fn(cache[f], cache.get(dep)))
                if sent.get(f) != eff:
                    sent[f] = eff
                    out.append((f, eff))
        if self._client is not None:
            for f, eff in out:
                self._client.publish(f"{self._topic_base}/{vin}/eff/{f}", eff, qos=1, retain=True)

    def known_vins(self):
        """Vehicles commands may be sent to: the ones streaming now, plus any the broker still holds
        retained telemetry for. After an add-on restart the store is empty until the car reconnects,
        and a sleeping car only reconnects once woken, so Wake must work from the retained data."""
        with self._lock:
            retained = set(self._heat) | set(self._announced)
        return set(self.store.vins()) | retained

    # commands -----------------------------------------------------------------------------------
    def handle_command(self, vin, key, payload):
        """Run one Home Assistant command; returns the result dict that is published."""
        result = {"command": key, "ok": False, "reason": "", "at": int(self.clock())}
        if not self._controls_on or self.commands is None:
            result["reason"] = "controls are turned off in the add-on"
        elif vin not in self.known_vins():
            result["reason"] = "unknown vehicle"
        else:
            handler = ha_controls.handler_for(key)
            if handler is None:
                result["reason"] = "unknown command"
            else:
                try:
                    steps = handler(payload, self.store.snapshot(vin))
                except ha_controls.Refused as exc:
                    steps, result["reason"] = None, str(exc)
                if steps is not None:
                    ok, reason = True, "nothing to do" if not steps else ""
                    for name, body in steps:
                        if name == "wake_up":
                            ok, reason = self.commands.wake(vin)
                        else:
                            ok, reason = self.commands.execute(vin, name, body)
                        if not ok:
                            break
                    result.update(ok=ok, reason=reason)
        if self._client is not None:
            self._client.publish(f"{self._topic_base}/{vin}/cmd_result", json.dumps(result), qos=1, retain=True)
        self.log(f"[ha-mqtt] command {key} for {vin[-6:]}: {'ok' if result['ok'] else result['reason']}")
        return result

    def _command_worker(self):
        while True:
            vin, key, payload = self._cmd_queue.get()
            try:
                self.handle_command(vin, key, payload)
            except Exception as exc:          # one bad command must not stop the worker
                self.log(f"[ha-mqtt] command error: {exc!r}")

    # main loop --------------------------------------------------------------------------------
    def tick(self):
        cfg = self.load_config()
        mq = (cfg.get("backends") or {}).get("mqtt") or {}
        enabled = bool(mq.get("enabled")) and mq.get("ha_discovery", True) is not False
        if not enabled:
            self._stop()
            return
        topic_base = mq.get("topic_base") or "telemetry"
        self._topic_base = topic_base
        self._controls_on = self.commands is not None and mq.get("ha_commands", True) is not False
        self._prefix = mq.get("discovery_prefix") or DEFAULT_DISCOVERY_PREFIX
        self._status_topic = f"{topic_base}/{ADDON_STATUS_SUFFIX}"
        broker = broker_settings(mq, self.discover)
        if not broker:
            self.log("[ha-mqtt] MQTT on but no broker found; discovery not published")
            return
        key = (broker["host"], broker["port"], broker["username"], topic_base, self._prefix)
        if self._client is None or key != self._client_key:
            self._stop()
            self._client = self.client_factory(
                broker, client_id=f"{mq.get('client_id') or 'fleet-telemetry'}-ha-discovery",
                will=(self._status_topic, "offline"),
                on_connect=self._on_connect, on_disconnect=self._on_disconnect,
                on_message=self._on_message)
            self._client_key = key
            return                              # announce on a later tick, once connected
        if not self._connected:
            return
        roster = self.roster_fn(cfg)
        entity_prefix = mq.get("entity_prefix") or None
        for vin in self.store.vins():
            name = vehicle_name(self.store.snapshot(vin), self.store.display_name(vin), vin)
            if name is None:
                first = self._first_seen.setdefault(vin, self.clock())
                if self.clock() - first < NAME_WAIT_SECS:
                    continue                    # the car's name usually arrives within minutes
                name = f"Tesla {vin[-6:]}"
            disc = build_discovery(vin, name, topic_base=topic_base,
                                   discovery_prefix=self._prefix, entity_prefix=entity_prefix,
                                   roster=roster, controls=self._controls_on)
            if self._controls_on:
                sw = software_payload(self.store.snapshot(vin))
                if sw is not None and self._software.get(vin) != sw:
                    self._client.publish(f"{topic_base}/{vin}/software", json.dumps(sw), qos=1, retain=True)
                    self._software[vin] = sw
            payloads = {t: json.dumps(c, sort_keys=True) for t, c in disc.items()}
            with self._lock:
                prev = self._announced.get(vin)
            if prev == payloads:
                continue
            for t in removed_topics(prev or {}, payloads):
                self._client.publish(t, "", qos=1, retain=True)   # empty retained = remove entity
            for t, p in payloads.items():
                if (prev or {}).get(t) != p:
                    self._client.publish(t, p, qos=1, retain=True)
            with self._lock:
                self._announced[vin] = payloads
            self.log(f"[ha-mqtt] announced {len(payloads)} entities for {vin[-6:]}")

    def _stop(self):
        if self._client is not None:
            try:
                self._client.publish(self._status_topic, "offline", qos=1, retain=True)
                self._client.loop_stop()
                self._client.disconnect()
            except Exception:
                pass
        self._client = None
        self._client_key = None
        self._connected = False
        with self._lock:
            self._announced.clear()

    def run_forever(self):
        while True:
            try:
                self.tick()
            except Exception as exc:          # never let discovery take anything else down
                self.log(f"[ha-mqtt] error: {exc!r}")
            time.sleep(self.interval if self._connected or self._client is None else 5)

    def start(self):
        self._worker = threading.Thread(target=self._command_worker, daemon=True)
        self._worker.start()
        t = threading.Thread(target=self.run_forever, daemon=True)
        t.start()
        return t


def _paho_client(broker, *, client_id, will, on_connect, on_disconnect, on_message):
    import paho.mqtt.client as mqtt
    try:                                       # paho 2.x
        client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION1, client_id=client_id)
    except AttributeError:                     # paho 1.x (Debian bookworm ships 1.6)
        client = mqtt.Client(client_id=client_id)
    if broker.get("username"):
        client.username_pw_set(broker["username"], broker.get("password") or "")
    client.will_set(will[0], will[1], qos=1, retain=True)
    client.on_connect = on_connect
    client.on_disconnect = on_disconnect
    client.on_message = on_message
    client.connect_async(broker["host"], int(broker["port"]), keepalive=60)
    client.loop_start()
    return client


def roster_from_shim_state(shim_state_path):
    """A callable giving the fields the car is asked to send (the wizard's field editor keeps its
    override in shim-state as telemetry_roster), or None for every known field."""
    def roster(_cfg):
        try:
            from app.control import tokens
            return set(fields.effective_roster(tokens.read_state(shim_state_path).get("telemetry_roster")))
        except Exception:
            return None
    return roster
