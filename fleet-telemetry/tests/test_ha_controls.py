"""Home Assistant controls: command mapping, dispatch through the publisher, and the command client."""
import json

import pytest

from app.control import commands
from app.sinks import ha_controls, ha_mqtt

VIN = "7SAYGDEE3PF000000"
HOME = {"latitude": 47.75, "longitude": -122.16}


def run(key, payload, snap=None):
    return ha_controls.handler_for(key)(payload, snap or {})


def test_command_mapping_matches_the_fleet_api():
    assert run("lock", "LOCK") == [("door_lock", {})]
    assert run("lock", "UNLOCK") == [("door_unlock", {})]
    assert run("flash_lights", "PRESS") == [("flash_lights", {})]
    assert run("play_fart", "PRESS") == [("remote_boombox", {"sound": 0})]
    assert run("keyless_driving", "PRESS") == [("remote_start_drive", {})]
    assert run("wake", "PRESS") == [("wake_up", {})]
    assert run("sentry_mode", "ON") == [("set_sentry_mode", {"on": True})]
    assert run("charge", "OFF") == [("charge_stop", {})]
    assert run("charge_limit", "85") == [("set_charge_limit", {"percent": 85})]
    assert run("charge_limit", "20") == [("set_charge_limit", {"percent": 50})]   # clamped
    assert run("charge_current", "32") == [("set_charging_amps", {"charging_amps": 32})]
    assert run("climate_mode", "heat_cool") == [("auto_conditioning_start", {})]
    assert run("climate_mode", "off") == [("auto_conditioning_stop", {})]
    assert run("climate_temperature", "21.3") == [("set_temps", {"driver_temp": 21.5, "passenger_temp": 21.5})]
    assert run("climate_preset", "dog") == [("set_climate_keeper_mode", {"climate_keeper_mode": 2})]
    assert run("auto_seat_climate_right", "ON") == [
        ("remote_auto_seat_climate_request", {"auto_seat_position": 2, "auto_climate_on": True})]
    assert run("charge_port_door", "OPEN") == [("charge_port_door_open", {})]
    assert run("frunk", "OPEN") == [("actuate_trunk", {"which_trunk": "front"})]


def test_location_commands_use_the_cars_position():
    assert run("homelink", "PRESS", {"Location": HOME}) == [
        ("trigger_homelink", {"lat": 47.75, "lon": -122.16})]
    assert run("windows", "CLOSE", {"Location": HOME}) == [
        ("window_control", {"command": "close", "lat": 47.75, "lon": -122.16})]
    with pytest.raises(ha_controls.Refused):
        run("homelink", "PRESS", {})


def test_heaters_start_climate_first_when_it_is_off():
    assert run("seat_heater_front_left", "high", {"HvacPower": "HvacPowerStateOff"}) == [
        ("auto_conditioning_start", {}), ("remote_seat_heater_request", {"heater": 0, "level": 3})]
    assert run("steering_wheel_heater", "low", {"HvacPower": "HvacPowerStateOn"}) == [
        ("remote_steering_wheel_heat_level_request", {"level": 1})]


def test_trunk_only_toggles_when_needed_and_refusals():
    closed = {"DoorState": {"TrunkRear": False}}
    assert run("trunk", "OPEN", closed) == [("actuate_trunk", {"which_trunk": "rear"})]
    assert run("trunk", "CLOSE", closed) == []
    with pytest.raises(ha_controls.Refused):
        run("frunk", "CLOSE")
    with pytest.raises(ha_controls.Refused):
        run("charge_cable_lock", "LOCK")
    with pytest.raises(ha_controls.Refused):
        run("update", "install", {"SoftwareUpdateVersion": ""})


def test_controls_are_announced_with_command_topics():
    disc = ha_mqtt.build_discovery(VIN, "DoodleMobile")
    node = "ft_7saygdee3pf000000"
    lock = disc[f"homeassistant/lock/{node}/lock/config"]
    assert lock["command_topic"] == f"telemetry/{VIN}/cmd/lock"
    assert lock["state_topic"] == f"telemetry/{VIN}/v/Locked"
    assert lock["default_entity_id"] == "lock.doodlemobile_telemetry_lock"
    climate = disc[f"homeassistant/climate/{node}/climate/config"]
    assert climate["mode_command_topic"] == f"telemetry/{VIN}/cmd/climate_mode"
    assert climate["current_temperature_topic"] == f"telemetry/{VIN}/v/InsideTemp"
    assert f"homeassistant/sensor/{node}/last_command/config" in disc
    no_ctl = ha_mqtt.build_discovery(VIN, "DoodleMobile", controls=False)
    assert not any("/lock/" in t for t in no_ctl)


class FakeCommands:
    def __init__(self, results=None):
        self.calls = []
        self.results = results or {}

    def execute(self, vin, name, body=None):
        self.calls.append((name, body))
        return self.results.get(name, (True, ""))

    def wake(self, vin):
        self.calls.append(("wake_up", None))
        return True, ""


class Store:
    def vins(self):
        return [VIN]

    def display_name(self, vin):
        return "DoodleMobile"

    def snapshot(self, vin):
        return {"HvacPower": "HvacPowerStateOff", "Location": HOME}


class Client:
    def __init__(self):
        self.published = []

    def publish(self, topic, payload, qos=0, retain=False):
        self.published.append((topic, payload))


def _pub(cmds, enabled=True):
    pub = ha_mqtt.DiscoveryPublisher(Store(), lambda: {}, commands=cmds, log=lambda m: None, clock=lambda: 5)
    pub._controls_on = enabled
    pub._client = Client()
    return pub


def test_command_runs_in_order_and_publishes_the_result():
    cmds = FakeCommands()
    pub = _pub(cmds)
    r = pub.handle_command(VIN, "seat_heater_front_left", "low")
    assert r["ok"] is True
    assert [c[0] for c in cmds.calls] == ["auto_conditioning_start", "remote_seat_heater_request"]
    topic, payload = pub._client.published[-1]
    assert topic == f"telemetry/{VIN}/cmd_result" and json.loads(payload)["command"] == "seat_heater_front_left"


def test_command_stops_at_the_first_failure():
    cmds = FakeCommands({"auto_conditioning_start": (False, "not allowed (HTTP 403)")})
    r = _pub(cmds).handle_command(VIN, "seat_heater_front_left", "low")
    assert r == {"command": "seat_heater_front_left", "ok": False, "reason": "not allowed (HTTP 403)", "at": 5}
    assert len(cmds.calls) == 1


def test_commands_refused_when_off_or_unknown_vehicle():
    cmds = FakeCommands()
    assert _pub(cmds, enabled=False).handle_command(VIN, "lock", "LOCK")["ok"] is False
    assert _pub(cmds).handle_command("OTHERVIN", "lock", "LOCK")["reason"] == "unknown vehicle"
    assert cmds.calls == []


def test_command_messages_are_queued_but_retained_ones_ignored():
    pub = _pub(FakeCommands())
    pub._prefix = "homeassistant"

    class Msg:
        def __init__(self, topic, payload, retain=False):
            self.topic, self.payload, self.retain = topic, payload, retain
    pub._on_message(None, None, Msg(f"telemetry/{VIN}/cmd/lock", b"LOCK"))
    pub._on_message(None, None, Msg(f"telemetry/{VIN}/cmd/lock", b"UNLOCK", retain=True))
    assert pub._cmd_queue.get_nowait() == (VIN, "lock", "LOCK")
    assert pub._cmd_queue.empty()


# --- command client --------------------------------------------------------------------------------
def _client(responses):
    calls = []

    def request(method, url, *, token, body=None, context=None, timeout=30):
        calls.append((method, url.split("/api/1/")[1], body))
        return responses.pop(0)

    c = commands.CommandClient(lambda: ("cid", "rt", "https://fleet"), lambda rt: None, "/nonexistent",
                               request=request, post_form=lambda url, f: {"access_token": "at", "expires_in": 28800},
                               sleep=lambda s: None, log=lambda m: None)
    c._ensure_proxy = lambda: (None, 1, None, None)
    return c, calls


def test_client_wakes_an_asleep_car_and_retries():
    c, calls = _client([(408, {}), (200, {"response": {"state": "asleep"}}),
                        (200, {"response": {"state": "online"}}), (200, {"response": {"result": True}})])
    assert c.execute(VIN, "door_lock") == (True, "")
    assert [x[1] for x in calls] == [f"vehicles/{VIN}/command/door_lock", f"vehicles/{VIN}/wake_up",
                                     f"vehicles/{VIN}", f"vehicles/{VIN}/command/door_lock"]


def test_client_reports_refusals_and_missing_scope():
    c, _ = _client([(200, {"response": {"result": False, "reason": "already_on"}})])
    assert c.execute(VIN, "auto_conditioning_start") == (False, "already_on")
    c, _ = _client([(403, {"error": "missing scopes"})])
    ok, reason = c.execute(VIN, "door_lock")
    assert not ok and "403" in reason and "missing scopes" in reason


def test_client_needs_a_login():
    c = commands.CommandClient(lambda: ("", "", "https://fleet"), lambda rt: None, "/nonexistent",
                               request=lambda *a, **k: (200, {}), log=lambda m: None)
    c._ensure_proxy = lambda: (None, 1, None, None)
    ok, reason = c.execute(VIN, "door_lock")
    assert not ok and "login" in reason
