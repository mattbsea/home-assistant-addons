"""Home Assistant MQTT discovery: pure config builder and the publisher's tick logic."""
import json

import fields
from app.sinks import ha_mqtt

VIN = "7SAYGDEE3PF000000"


def test_every_curated_field_has_an_entity():
    covered = {spec.get("field", key) for key, spec in ha_mqtt.ENTITIES.items()} | \
        set(ha_mqtt.ha_controls.STATE_FIELDS)
    missing = set(fields.TELEMETRY_FIELDS) - covered
    assert not missing, f"curated roster fields without a Home Assistant entity: {sorted(missing)}"


def test_discovery_points_at_the_binarys_topics():
    disc = ha_mqtt.build_discovery(VIN, "DoodleMobile", topic_base="telemetry")
    soc = disc["homeassistant/sensor/ft_7saygdee3pf000000/soc/config"]
    assert soc["state_topic"] == f"telemetry/{VIN}/v/Soc"
    assert soc["unit_of_measurement"] == "%" and soc["device_class"] == "battery"
    assert soc["default_entity_id"] == "sensor.doodlemobile_telemetry_soc"
    assert soc["device"]["name"] == "DoodleMobile"
    assert soc["availability"] == [{"topic": "telemetry/_addon/status"}]
    # location is a GPS device_tracker reading the JSON object as attributes
    loc = disc["homeassistant/device_tracker/ft_7saygdee3pf000000/location/config"]
    assert loc["json_attributes_topic"] == f"telemetry/{VIN}/v/Location"
    assert "state_topic" not in loc
    # every door comes from the single DoorState topic
    doors = [c for t, c in disc.items() if t.split("/")[3].startswith("door_state")]
    assert len(doors) == 6 and {c["state_topic"] for c in doors} == {f"telemetry/{VIN}/v/DoorState"}
    # connectivity sensor always present
    assert "homeassistant/binary_sensor/ft_7saygdee3pf000000/connected/config" in disc


def test_unique_ids_and_entity_ids_are_unique():
    disc = ha_mqtt.build_discovery(VIN, "Car")
    uids = [c["unique_id"] for c in disc.values()]
    eids = [c["default_entity_id"] for c in disc.values()]
    assert len(uids) == len(set(uids)) and len(eids) == len(set(eids))


def test_roster_limits_entities():
    disc = ha_mqtt.build_discovery(VIN, "Car", roster={"Soc", "DoorState"}, controls=False)
    keys = {t.split("/")[3] for t in disc}
    assert keys == {"soc", "connected"} | {f"door_state_{k}" for k in
                                           ("driver_front", "passenger_front", "driver_rear",
                                            "passenger_rear", "trunk_front", "trunk_rear")}


def test_snake_case():
    assert ha_mqtt._snake("ACChargingPower") == "ac_charging_power"
    assert ha_mqtt._snake("TpmsPressureFl") == "tpms_pressure_fl"
    assert ha_mqtt._snake("DiTorqueActualF") == "di_torque_actual_f"


def test_broker_settings_explicit_and_discovered():
    assert ha_mqtt.broker_settings({"broker": "10.0.0.5:1884", "username": "u", "password": "p"}) == \
        {"host": "10.0.0.5", "port": 1884, "username": "u", "password": "p"}
    found = {"host": "core-mosquitto", "port": 1883, "username": "a", "password": "b"}
    assert ha_mqtt.broker_settings({"broker": ""}, discover=lambda: found) == found
    assert ha_mqtt.broker_settings({"broker": ""}, discover=lambda: None) is None


def test_vehicle_name_prefers_telemetry_then_fleet_then_none():
    assert ha_mqtt.vehicle_name({"VehicleName": "Red Car"}, "Old", VIN) == "Red Car"
    assert ha_mqtt.vehicle_name({}, "DoodleMobile", VIN) == "DoodleMobile"
    assert ha_mqtt.vehicle_name({}, VIN, VIN) is None          # Store falls back to the VIN itself
    assert ha_mqtt.slug("Doodle Mobile!") == "doodle_mobile"


class FakeStore:
    def __init__(self, vins, name="DoodleMobile", snap=None):
        self._vins = vins
        self.name = name
        self.snap = snap or {}

    def vins(self):
        return list(self._vins)

    def display_name(self, vin):
        return self.name

    def snapshot(self, vin):
        return dict(self.snap)


class FakeClient:
    def __init__(self):
        self.published = []
        self.subscribed = []
        self.stopped = False

    def publish(self, topic, payload, qos=0, retain=False):
        self.published.append((topic, payload, retain))

    def subscribe(self, topic):
        self.subscribed.append(topic)

    def loop_stop(self):
        self.stopped = True

    def disconnect(self):
        pass


def _publisher(cfg, store, commands=None, clock=None):
    made = []

    def factory(broker, **kw):
        c = FakeClient()
        c.kw = kw
        made.append(c)
        return c

    pub = ha_mqtt.DiscoveryPublisher(
        store, lambda: cfg, client_factory=factory, log=lambda m: None,
        discover=lambda: {"host": "core-mosquitto", "port": 1883, "username": "", "password": ""},
        commands=commands, **({"clock": clock} if clock else {}))
    return pub, made


def test_publisher_idle_when_mqtt_off():
    pub, made = _publisher({"backends": {"mqtt": {"enabled": False}}}, FakeStore([VIN]))
    pub.tick()
    assert made == []


def test_publisher_respects_ha_discovery_off():
    pub, made = _publisher({"backends": {"mqtt": {"enabled": True, "ha_discovery": False}}},
                           FakeStore([VIN]))
    pub.tick()
    assert made == []


def test_publisher_announces_once_after_connect_and_again_after_ha_restart():
    cfg = {"backends": {"mqtt": {"enabled": True, "topic_base": "telemetry"}}}
    pub, made = _publisher(cfg, FakeStore([VIN]))
    pub.tick()                                   # creates the client
    client = made[0]
    assert client.kw["will"] == ("telemetry/_addon/status", "offline")
    pub._on_connect(client, None, {}, 0)         # broker accepted
    assert ("telemetry/_addon/status", "online", True) in client.published
    assert client.subscribed[:2] == ["homeassistant/status", "telemetry/+/cmd/+"]
    client.published.clear()
    pub.tick()
    configs = [p for p in client.published if p[0].endswith("/config")]
    assert configs and all(r for _t, _p, r in configs)
    assert all(json.loads(p)["device"]["serial_number"] == VIN for _t, p, _r in configs)
    client.published.clear()
    pub.tick()
    assert client.published == []                # unchanged -> nothing republished

    class Msg:
        topic = "homeassistant/status"
        payload = b"online"
    pub._on_message(client, None, Msg())
    pub.tick()
    assert len([p for p in client.published if p[0].endswith("/config")]) == len(configs)


def test_publisher_removes_entities_for_dropped_fields():
    cfg = {"backends": {"mqtt": {"enabled": True}}}
    roster = {"value": {"Soc", "BatteryLevel"}}
    pub, made = _publisher(cfg, FakeStore([VIN]))
    pub.roster_fn = lambda _c: roster["value"]
    pub.tick()
    client = made[0]
    pub._on_connect(client, None, {}, 0)
    pub.tick()
    client.published.clear()
    roster["value"] = {"Soc"}
    pub.tick()
    assert ("homeassistant/sensor/ft_7saygdee3pf000000/battery_level/config", "", True) in client.published


def test_publisher_disconnects_when_turned_off():
    cfg = {"backends": {"mqtt": {"enabled": True}}}
    pub, made = _publisher(cfg, FakeStore([VIN]))
    pub.tick()
    client = made[0]
    pub._on_connect(client, None, {}, 0)
    cfg["backends"]["mqtt"]["enabled"] = False
    pub.tick()
    assert client.stopped
    assert ("telemetry/_addon/status", "offline", True) in client.published


def test_device_waits_for_the_cars_name_then_falls_back():
    now = {"t": 1000.0}
    store = FakeStore([VIN], name=VIN)                 # name not known yet
    pub, made = _publisher({"backends": {"mqtt": {"enabled": True}}}, store, clock=lambda: now["t"])
    pub.tick()
    client = made[0]
    pub._on_connect(client, None, {}, 0)
    client.published.clear()
    pub.tick()
    assert not [p for p in client.published if p[0].endswith("/config")]
    store.snap = {"VehicleName": "DoodleMobile"}       # the car reports its name
    pub.tick()
    names = {json.loads(p)["device"]["name"] for t, p, _r in client.published if t.endswith("/config")}
    assert names == {"DoodleMobile"}
    # a car that never reports a name is announced under its VIN after the wait
    store2 = FakeStore([VIN], name=VIN)
    pub2, made2 = _publisher({"backends": {"mqtt": {"enabled": True}}}, store2, clock=lambda: now["t"])
    pub2.tick()
    pub2._on_connect(made2[0], None, {}, 0)
    pub2.tick()
    now["t"] += ha_mqtt.NAME_WAIT_SECS + 1
    pub2.tick()
    names = {json.loads(p)["device"]["name"] for t, p, _r in made2[0].published if t.endswith("/config")}
    assert names == {"Tesla 000000"}


def test_renaming_the_car_reannounces_with_the_new_device_name():
    store = FakeStore([VIN], snap={"VehicleName": "Old Name"})
    pub, made = _publisher({"backends": {"mqtt": {"enabled": True}}}, store)
    pub.tick()
    client = made[0]
    pub._on_connect(client, None, {}, 0)
    pub.tick()
    client.published.clear()
    store.snap = {"VehicleName": "New Name"}
    pub.tick()
    names = {json.loads(p)["device"]["name"] for t, p, _r in client.published if t.endswith("/config")}
    assert names == {"New Name"}


def test_display_precision_by_unit():
    disc = ha_mqtt.build_discovery(VIN, "Car", controls=False)
    node = "ft_7saygdee3pf000000"
    assert disc[f"homeassistant/sensor/{node}/battery_level/config"]["suggested_display_precision"] == 0
    assert disc[f"homeassistant/sensor/{node}/odometer/config"]["suggested_display_precision"] == 0
    assert disc[f"homeassistant/sensor/{node}/inside_temp/config"]["suggested_display_precision"] == 1


def test_software_payload():
    assert ha_mqtt.software_payload({}) is None
    assert ha_mqtt.software_payload({"Version": "2026.44.25.15 abc123", "SoftwareUpdateVersion": ""}) == \
        {"installed_version": "2026.44.25.15", "latest_version": "2026.44.25.15"}
    assert ha_mqtt.software_payload({"Version": "2026.44.25.15 abc", "SoftwareUpdateVersion": "2026.50.1"}) == \
        {"installed_version": "2026.44.25.15", "latest_version": "2026.50.1"}


def test_software_topic_published_once_per_change():
    store = FakeStore([VIN], snap={"VehicleName": "Car", "Version": "2026.44.25.15 abc"})
    pub, made = _publisher({"backends": {"mqtt": {"enabled": True}}}, store, commands=object())
    pub.tick()
    client = made[0]
    pub._on_connect(client, None, {}, 0)
    pub.tick()
    sw = [p for t, p, _r in client.published if t == f"telemetry/{VIN}/software"]
    assert [json.loads(p) for p in sw] == [{"installed_version": "2026.44.25.15", "latest_version": "2026.44.25.15"}]
    client.published.clear()
    pub.tick()
    assert not [t for t, _p, _r in client.published if t.endswith("/software")]


def test_effective_heat_is_off_while_climate_is_off():
    assert ha_mqtt.effective_heat(2, "HvacPowerStateOff") == 0
    assert ha_mqtt.effective_heat(2, "HvacPowerStateOn") == 2
    assert ha_mqtt.effective_heat(2, None) == 2           # climate state not known yet
    assert ha_mqtt.effective_heat(None, "HvacPowerStateOff") is None


def test_heater_selects_follow_the_effective_level():
    disc = ha_mqtt.build_discovery(VIN, "DoodleMobile")
    sel = {json.dumps(c["default_entity_id"]): c for c in disc.values() if c.get("default_entity_id", "").startswith("select.")}
    left = next(c for c in disc.values() if c.get("default_entity_id") == "select.doodlemobile_telemetry_seat_heater_front_left")
    wheel = next(c for c in disc.values() if c.get("default_entity_id") == "select.doodlemobile_telemetry_steering_wheel_heater")
    assert left["state_topic"] == f"telemetry/{VIN}/eff/SeatHeaterLeft"
    assert wheel["state_topic"] == f"telemetry/{VIN}/eff/HvacSteeringWheelHeatLevel"
    assert "heater" not in left
    assert sel


def test_publisher_republishes_effective_heater_levels():
    cfg = {"backends": {"mqtt": {"enabled": True, "topic_base": "telemetry"}}}
    pub, made = _publisher(cfg, FakeStore([VIN]))
    pub.tick()
    client = made[0]
    pub._on_connect(client, None, {}, 0)
    assert f"telemetry/+/v/SeatHeaterLeft" in client.subscribed
    client.published.clear()

    class Msg:
        def __init__(self, field, payload, retain=True):
            self.topic, self.payload, self.retain = f"telemetry/{VIN}/v/{field}", payload, retain

    pub._on_message(client, None, Msg("SeatHeaterLeft", b"2"))
    assert client.published[-1] == (f"telemetry/{VIN}/eff/SeatHeaterLeft", "2", True)
    pub._on_message(client, None, Msg("HvacPower", b'"HvacPowerStateOff"'))
    assert client.published[-1] == (f"telemetry/{VIN}/eff/SeatHeaterLeft", "0", True)
    n = len(client.published)
    pub._on_message(client, None, Msg("HvacPower", b'"HvacPowerStateOff"'))
    assert len(client.published) == n                    # unchanged -> not republished
    pub._on_message(client, None, Msg("HvacPower", b'"HvacPowerStateOn"'))
    assert client.published[-1] == (f"telemetry/{VIN}/eff/SeatHeaterLeft", "2", True)


def test_wake_works_after_restart_from_retained_telemetry():
    class Cmds:
        def __init__(self):
            self.calls = []

        def wake(self, vin):
            self.calls.append(("wake", vin))
            return True, ""

    cfg = {"backends": {"mqtt": {"enabled": True, "topic_base": "telemetry"}}}
    cmds = Cmds()
    pub, made = _publisher(cfg, FakeStore([]), commands=cmds)   # store empty: just restarted
    pub.tick()
    client = made[0]
    pub._on_connect(client, None, {}, 0)
    pub.tick()
    assert pub.handle_command(VIN, "wake", "PRESS")["reason"] == "unknown vehicle"

    class Msg:
        topic, payload, retain = f"telemetry/{VIN}/v/HvacPower", b'"HvacPowerStateOff"', True
    pub._on_message(client, None, Msg())                    # retained data from before the restart
    assert pub.handle_command(VIN, "wake", "PRESS")["ok"] is True
    assert cmds.calls == [("wake", VIN)]
    assert pub.handle_command("OTHERVIN", "wake", "PRESS")["reason"] == "unknown vehicle"


def test_charger_voltage_is_zero_while_unplugged():
    assert ha_mqtt.effective_charger_voltage(1.65, "DetailedChargeStateDisconnected") == 0
    assert ha_mqtt.effective_charger_voltage(232.8, "DetailedChargeStateCharging") == 232.8
    assert ha_mqtt.effective_charger_voltage(1.65, None) == 1.65
    disc = ha_mqtt.build_discovery(VIN, "DoodleMobile")
    cv = next(c for c in disc.values() if c.get("default_entity_id") == "sensor.doodlemobile_telemetry_charger_voltage")
    assert cv["state_topic"] == f"telemetry/{VIN}/eff/ChargerVoltage"
    assert "eff" not in cv


def test_publisher_republishes_effective_charger_voltage():
    cfg = {"backends": {"mqtt": {"enabled": True, "topic_base": "telemetry"}}}
    pub, made = _publisher(cfg, FakeStore([VIN]))
    pub.tick()
    client = made[0]
    pub._on_connect(client, None, {}, 0)
    assert "telemetry/+/v/DetailedChargeState" in client.subscribed

    class Msg:
        def __init__(self, field, payload):
            self.topic, self.payload, self.retain = f"telemetry/{VIN}/v/{field}", payload, True

    pub._on_message(client, None, Msg("ChargerVoltage", b"1.65"))
    assert client.published[-1] == (f"telemetry/{VIN}/eff/ChargerVoltage", "1.65", True)
    pub._on_message(client, None, Msg("DetailedChargeState", b'"DetailedChargeStateDisconnected"'))
    assert client.published[-1] == (f"telemetry/{VIN}/eff/ChargerVoltage", "0", True)
