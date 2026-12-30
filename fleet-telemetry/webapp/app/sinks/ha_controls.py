"""Home Assistant controls (MQTT command entities) for the Tesla Fleet commands.

Each control is announced with MQTT discovery next to the read-only telemetry entities. Home Assistant
publishes to ``<topic_base>/<VIN>/cmd/<key>``; the add-on turns that into one or more signed Fleet-API
commands (see app.control.commands) and publishes the outcome to ``<topic_base>/<VIN>/cmd_result``.
State comes from the telemetry topics, so a control shows the car's real state once it reports back.

Covers the controls the Home Assistant Tesla Fleet integration offers. Its media player has no MQTT
equivalent in Home Assistant, so it is not included.
"""
import fields

SEAT_LEVELS = ["off", "low", "medium", "high"]
WHEEL_LEVELS = {"off": 0, "low": 1, "high": 3}
KEEPER_PRESETS = {"none": 0, "keep": 1, "dog": 2, "camp": 3}
KEEPER_STATE = {"Off": "none", "On": "keep", "Dog": "dog", "Party": "camp"}


class Refused(Exception):
    """The control can't do this (e.g. closing the frunk); the reason is reported to the user."""


def _state(snap, field):
    return fields.strip_state(snap.get(field))


def _latlon(snap):
    lat, lon = fields.parse_location(snap.get("Location"))
    if lat is None:
        raise Refused("the car's location is not known yet")
    return lat, lon


def _climate_on_first(snap):
    """Seat and wheel heaters only work with climate on; the Fleet integration starts it first."""
    return [] if _state(snap, "HvacPower") not in (None, "Off") else [("auto_conditioning_start", {})]


def _on(payload):
    return str(payload).strip().upper() in ("ON", "TRUE", "1")


# --- handlers: (payload, snapshot) -> [(command, body)] ; "wake_up" is the unsigned wake call -----
def h_press(command, body=None):
    return lambda _p, _s: [(command, dict(body or {}))]


def h_homelink(_p, snap):
    lat, lon = _latlon(snap)
    return [("trigger_homelink", {"lat": lat, "lon": lon})]


def h_switch(on_cmd, off_cmd=None, key="on"):
    def h(p, _s):
        if off_cmd is None:
            return [(on_cmd, {key: _on(p)})]
        return [(on_cmd if _on(p) else off_cmd, {})]
    return h


def h_seat_climate(position):
    return lambda p, _s: [("remote_auto_seat_climate_request",
                           {"auto_seat_position": position, "auto_climate_on": _on(p)})]


def h_lock(p, _s):
    return [("door_lock" if str(p).upper() == "LOCK" else "door_unlock", {})]


def h_cable_lock(p, _s):
    if str(p).upper() == "LOCK":
        raise Refused("the charge cable can only be unlocked remotely")
    return [("charge_port_door_open", {})]


def h_windows(p, snap):
    if str(p).upper() == "OPEN":
        return [("window_control", {"command": "vent", "lat": 0, "lon": 0})]
    lat, lon = _latlon(snap)
    return [("window_control", {"command": "close", "lat": lat, "lon": lon})]


def h_charge_port(p, _s):
    return [("charge_port_door_open" if str(p).upper() == "OPEN" else "charge_port_door_close", {})]


def h_frunk(p, _s):
    if str(p).upper() != "OPEN":
        raise Refused("the frunk can only be opened remotely")
    return [("actuate_trunk", {"which_trunk": "front"})]


def h_trunk(p, snap):
    doors = snap.get("DoorState") if isinstance(snap.get("DoorState"), dict) else {}
    is_open = bool(doors.get("TrunkRear"))
    want_open = str(p).upper() == "OPEN"
    if doors and is_open == want_open:
        return []                                   # actuate_trunk toggles; already there
    return [("actuate_trunk", {"which_trunk": "rear"})]


def h_climate_mode(p, _s):
    return [("auto_conditioning_stop" if str(p).lower() == "off" else "auto_conditioning_start", {})]


def h_climate_temp(p, _s):
    try:
        t = round(float(p) * 2) / 2
    except ValueError:
        raise Refused(f"not a temperature: {p}")
    return [("set_temps", {"driver_temp": t, "passenger_temp": t})]


def h_climate_preset(p, _s):
    if p not in KEEPER_PRESETS:
        raise Refused(f"unknown climate keeper mode: {p}")
    return [("set_climate_keeper_mode", {"climate_keeper_mode": KEEPER_PRESETS[p]})]


def h_number(command, key, lo, hi):
    def h(p, _s):
        try:
            v = int(round(float(p)))
        except ValueError:
            raise Refused(f"not a number: {p}")
        return [(command, {key: max(lo, min(hi, v))})]
    return h


def h_seat_heater(heater):
    def h(p, snap):
        if p not in SEAT_LEVELS:
            raise Refused(f"unknown seat heater level: {p}")
        return _climate_on_first(snap) + [("remote_seat_heater_request",
                                           {"heater": heater, "level": SEAT_LEVELS.index(p)})]
    return h


def h_wheel_heater(p, snap):
    if p not in WHEEL_LEVELS:
        raise Refused(f"unknown steering wheel heater level: {p}")
    return _climate_on_first(snap) + [("remote_steering_wheel_heat_level_request",
                                       {"level": WHEEL_LEVELS[p]})]


def h_install(_p, snap):
    if not fields.strip_state(snap.get("SoftwareUpdateVersion")):
        raise Refused("no software update is waiting")
    return [("schedule_software_update", {"offset_sec": 0})]


# --- state templates -----------------------------------------------------------------------------
def _enum_is(prefix, *values, on="ON", off="OFF"):
    vals = "', '".join(values)
    return ("{{ '" + on + "' if (value_json | string | regex_replace('^" + prefix + "', '')) in ['" + vals +
            "'] else '" + off + "' }}")


BOOL_ON = "{{ 'ON' if (value_json | string | lower) in ('true', '1') else 'OFF' }}"

# key -> spec. `state` is the telemetry field the entity reads (None = no state, assumed).
# Remaining keys are copied into the discovery config. `handler` maps a command payload to commands.
CONTROLS = {
    # buttons
    "wake":            {"component": "button", "name": "Wake up", "icon": "mdi:sleep-off",
                        "handler": h_press("wake_up")},
    "flash_lights":    {"component": "button", "name": "Flash lights", "icon": "mdi:flashlight",
                        "handler": h_press("flash_lights")},
    "honk_horn":       {"component": "button", "name": "Honk horn", "icon": "mdi:bullhorn",
                        "handler": h_press("honk_horn")},
    "keyless_driving": {"component": "button", "name": "Keyless driving", "icon": "mdi:car-key",
                        "handler": h_press("remote_start_drive")},
    "play_fart":       {"component": "button", "name": "Play fart", "icon": "mdi:volume-high",
                        "handler": h_press("remote_boombox", {"sound": 0})},
    "homelink":        {"component": "button", "name": "Homelink", "icon": "mdi:garage",
                        "handler": h_homelink},
    # switches
    "sentry_mode":     {"component": "switch", "name": "Sentry mode", "icon": "mdi:cctv",
                        "state": "SentryMode",
                        "value_template": _enum_is("SentryModeState", "Off", on="OFF", off="ON"),
                        "handler": h_switch("set_sentry_mode")},
    "charge":          {"component": "switch", "name": "Charge", "icon": "mdi:ev-station",
                        "state": "DetailedChargeState",
                        "value_template": _enum_is("DetailedChargeState", "Charging", "Starting"),
                        "handler": h_switch("charge_start", "charge_stop")},
    "defrost":         {"component": "switch", "name": "Defrost", "icon": "mdi:car-defrost-front",
                        "state": "DefrostMode",
                        "value_template": _enum_is("DefrostModeState", "Off", "Unknown", on="OFF", off="ON"),
                        "handler": h_switch("set_preconditioning_max")},
    "auto_seat_climate_left":  {"component": "switch", "name": "Auto seat climate left",
                                "state": "AutoSeatClimateLeft", "value_template": BOOL_ON,
                                "handler": h_seat_climate(1)},
    "auto_seat_climate_right": {"component": "switch", "name": "Auto seat climate right",
                                "state": "AutoSeatClimateRight", "value_template": BOOL_ON,
                                "handler": h_seat_climate(2)},
    "auto_steering_wheel_heater": {"component": "switch", "name": "Auto steering wheel heater",
                                   "state": "HvacSteeringWheelHeatAuto", "value_template": BOOL_ON,
                                   "handler": h_switch("remote_auto_steering_wheel_heat_climate_request")},
    # locks
    "lock":            {"component": "lock", "name": "Lock", "state": "Locked",
                        "value_template": "{{ 'LOCKED' if (value_json | string | lower) in ('true', '1') else 'UNLOCKED' }}",
                        "handler": h_lock},
    "charge_cable_lock": {"component": "lock", "name": "Charge cable lock", "state": "ChargePortLatch",
                          "value_template": _enum_is("ChargePortLatch", "Engaged", on="LOCKED", off="UNLOCKED"),
                          "handler": h_cable_lock},
    # covers
    "windows":         {"component": "cover", "name": "Windows", "device_class": "window",
                        "handler": h_windows},
    "charge_port_door": {"component": "cover", "name": "Charge port door", "device_class": "door",
                         "state": "ChargePortDoorOpen",
                         "value_template": "{{ 'open' if (value_json | string | lower) in ('true', '1') else 'closed' }}",
                         "handler": h_charge_port},
    "frunk":           {"component": "cover", "name": "Frunk", "device_class": "door", "state": "DoorState",
                        "value_template": "{{ 'open' if value_json.TrunkFront else 'closed' }}",
                        "handler": h_frunk},
    "trunk":           {"component": "cover", "name": "Trunk", "device_class": "door", "state": "DoorState",
                        "value_template": "{{ 'open' if value_json.TrunkRear else 'closed' }}",
                        "handler": h_trunk},
    # climate: three command topics share the "climate" key (see build_controls)
    "climate":         {"component": "climate", "name": "Climate", "icon": "mdi:car-defrost-front"},
    # numbers
    "charge_limit":    {"component": "number", "name": "Charge limit", "state": "ChargeLimitSoc",
                        "min": 50, "max": 100, "step": 1, "unit_of_measurement": "%",
                        "value_template": "{{ value_json | float(none) }}", "mode": "slider",
                        "handler": h_number("set_charge_limit", "percent", 50, 100)},
    "charge_current":  {"component": "number", "name": "Charge current", "state": "ChargeCurrentRequest",
                        "min": 1, "max": 48, "step": 1, "unit_of_measurement": "A", "device_class": "current",
                        "value_template": "{{ value_json | float(none) }}", "mode": "box",
                        "handler": h_number("set_charging_amps", "charging_amps", 1, 48)},
    # selects
    "seat_heater_front_left":  {"component": "select", "name": "Seat heater front left",
                                "options": SEAT_LEVELS, "state": "SeatHeaterLeft",
                                "value_template": "{{ ['off', 'low', 'medium', 'high'][value_json | int(0)] if (value_json | int(0)) in [0, 1, 2, 3] else none }}",
                                "handler": h_seat_heater(0), "heater": True},
    "seat_heater_front_right": {"component": "select", "name": "Seat heater front right",
                                "options": SEAT_LEVELS, "state": "SeatHeaterRight",
                                "value_template": "{{ ['off', 'low', 'medium', 'high'][value_json | int(0)] if (value_json | int(0)) in [0, 1, 2, 3] else none }}",
                                "handler": h_seat_heater(1), "heater": True},
    "steering_wheel_heater":   {"component": "select", "name": "Steering wheel heater",
                                "options": list(WHEEL_LEVELS), "state": "HvacSteeringWheelHeatLevel",
                                "value_template": "{{ {0: 'off', 1: 'low', 3: 'high'}.get(value_json | int(-1)) }}",
                                "handler": h_wheel_heater, "heater": True},
    # software update
    "update":          {"component": "update", "name": "Software update", "handler": h_install},
}

CLIMATE_HANDLERS = {"climate_mode": h_climate_mode, "climate_temperature": h_climate_temp,
                    "climate_preset": h_climate_preset}

# Telemetry fields the controls read their state from (added to the requested roster).
STATE_FIELDS = sorted({s["state"] for s in CONTROLS.values() if s.get("state")} |
                      {"HvacPower", "HvacLeftTemperatureRequest", "InsideTemp", "ClimateKeeperMode",
                       "Version", "SoftwareUpdateVersion"})


def handler_for(key):
    if key in CLIMATE_HANDLERS:
        return CLIMATE_HANDLERS[key]
    spec = CONTROLS.get(key)
    return spec.get("handler") if spec else None


def build_controls(vin, *, topic_base, node, dev, avail, discovery_prefix, entity_id, uid):
    """{discovery_topic: config} for every control of one vehicle. `entity_id(comp, key)` and
    `uid(key)` come from ha_mqtt so ids follow the same scheme as the sensors."""
    out = {}
    v = f"{topic_base}/{vin}/v"
    cmd = f"{topic_base}/{vin}/cmd"
    for key, spec in CONTROLS.items():
        comp = spec["component"]
        cfg = {k: val for k, val in spec.items() if k not in ("component", "handler", "state", "heater")}
        if comp == "climate":
            cfg.update({
                "modes": ["off", "heat_cool"],
                "mode_command_topic": f"{cmd}/climate_mode",
                "mode_state_topic": f"{v}/HvacPower",
                "mode_state_template": _enum_is("HvacPowerState", "Off", "Unknown", on="off", off="heat_cool"),
                "temperature_command_topic": f"{cmd}/climate_temperature",
                "temperature_state_topic": f"{v}/HvacLeftTemperatureRequest",
                "temperature_state_template": "{{ value_json | float(none) }}",
                "current_temperature_topic": f"{v}/InsideTemp",
                "current_temperature_template": "{{ value_json | float(none) }}",
                "preset_modes": [m for m in KEEPER_PRESETS if m != "none"],
                "preset_mode_command_topic": f"{cmd}/climate_preset",
                "preset_mode_state_topic": f"{v}/ClimateKeeperMode",
                "preset_mode_value_template": ("{{ {'Off': 'none', 'On': 'keep', 'Dog': 'dog', 'Party': 'camp'}"
                                               ".get(value_json | string | regex_replace('^ClimateKeeperModeState', ''), 'none') }}"),
                "temperature_unit": "C", "min_temp": 15, "max_temp": 28, "temp_step": 0.5,
                "precision": 0.5,
            })
        elif comp == "update":
            cfg.update({
                # The add-on publishes {installed_version, latest_version} here (see ha_mqtt), so
                # "no update waiting" reads as up to date instead of unknown.
                "state_topic": f"{topic_base}/{vin}/software",
                "command_topic": f"{cmd}/{key}",
                "payload_install": "install",
            })
        else:
            cfg["command_topic"] = f"{cmd}/{key}"
            if spec.get("state") and spec.get("heater"):
                # The car keeps reporting the last chosen heat level while climate is off; the
                # add-on republishes an effective level (0 when climate is off) under eff/.
                cfg["state_topic"] = f"{topic_base}/{vin}/eff/{spec['state']}"
            elif spec.get("state"):
                cfg["state_topic"] = f"{v}/{spec['state']}"
            if comp == "lock":
                cfg.update({"payload_lock": "LOCK", "payload_unlock": "UNLOCK"})
            if comp == "cover":
                cfg.update({"payload_open": "OPEN", "payload_close": "CLOSE", "payload_stop": None})
                if spec.get("state"):
                    cfg.update({"state_open": "open", "state_closed": "closed"})
            if comp == "switch":
                cfg.update({"payload_on": "ON", "payload_off": "OFF"})
            if comp == "button":
                cfg["payload_press"] = "PRESS"
        cfg.update({"unique_id": uid(key), "default_entity_id": entity_id(comp, key),
                    "device": dev, "availability": avail})
        out[f"{discovery_prefix}/{comp}/{node}/{key}/config"] = cfg
    # last command result, so a refusal (asleep, missing scope, ...) is visible in Home Assistant
    out[f"{discovery_prefix}/sensor/{node}/last_command/config"] = {
        "name": "Last command", "icon": "mdi:console",
        "state_topic": f"{topic_base}/{vin}/cmd_result",
        "value_template": "{{ value_json.command ~ (': ok' if value_json.ok else ': ' ~ value_json.reason) }}",
        "json_attributes_topic": f"{topic_base}/{vin}/cmd_result",
        "unique_id": uid("last_command"), "default_entity_id": entity_id("sensor", "last_command"),
        "device": dev, "availability": avail, "entity_category": "diagnostic",
    }
    return out
