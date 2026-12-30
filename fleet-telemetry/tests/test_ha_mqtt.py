"""Home Assistant MQTT discovery: pure config builder and the publisher's tick logic."""
import json

import fields
from app.sinks import ha_mqtt

VIN = "7SAYGDEE3PF000000"


def test_every_curated_field_has_an_entity():
    covered = {spec.get("field", key) for key, spec in ha_mqtt.ENTITIES.items()}
    missing = set(fields.TELEMETRY_FIELDS) - covered
    assert not missing, f"curated roster fields without a Home Assistant entity: {sorted(missing)}"


def test_discovery_points_at_the_binarys_topics():
    disc = ha_mqtt.build_discovery(VIN, "DoodleMobile", topic_base="telemetry")
    soc = disc["homeassistant/sensor/ft_7saygdee3pf000000/soc/config"]
    assert soc["state_topic"] == f"telemetry/{VIN}/v/Soc"
    assert soc["unit_of_measurement"] == "%" and soc["device_class"] == "battery"
    assert soc["default_entity_id"] == "sensor.tesla_telemetry_soc"
    assert soc["device"]["name"] == "DoodleMobile Telemetry"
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
    disc = ha_mqtt.build_discovery(VIN, "Car", roster={"Soc", "DoorState"})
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


class FakeStore:
    def __init__(self, vins):
        self._vins = vins

    def vins(self):
        return list(self._vins)

    def display_name(self, vin):
        return "DoodleMobile"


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


def _publisher(cfg, store):
    made = []

    def factory(broker, **kw):
        c = FakeClient()
        c.kw = kw
        made.append(c)
        return c

    pub = ha_mqtt.DiscoveryPublisher(
        store, lambda: cfg, client_factory=factory, log=lambda m: None,
        discover=lambda: {"host": "core-mosquitto", "port": 1883, "username": "", "password": ""})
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
    assert client.subscribed == ["homeassistant/status"]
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
