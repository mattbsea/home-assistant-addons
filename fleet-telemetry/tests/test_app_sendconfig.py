"""Phase 3 — send-config payload helpers (the proxy orchestration is verified at cutover)."""
import importlib

sendconfig = importlib.import_module("app.control.sendconfig")
fields = importlib.import_module("fields")

LEAF = "-----BEGIN CERTIFICATE-----\nLEAF\n-----END CERTIFICATE-----"
INT1 = "-----BEGIN CERTIFICATE-----\nINT1\n-----END CERTIFICATE-----"
INT2 = "-----BEGIN CERTIFICATE-----\nINT2\n-----END CERTIFICATE-----"


def test_extract_ca_chain_drops_leaf():
    chain = sendconfig.extract_ca_chain("\n".join([LEAF, INT1, INT2]))
    assert "LEAF" not in chain
    assert "INT1" in chain and "INT2" in chain


def test_extract_ca_chain_single_cert_is_empty():
    assert sendconfig.extract_ca_chain(LEAF) == ""


def test_build_request_shape_uses_field_roster():
    req = sendconfig.build_request("doodle.mbarclay.org", 4443, "CA", ["VIN1", "VIN2"])
    assert req["vins"] == ["VIN1", "VIN2"]
    cfg = req["config"]
    assert cfg["hostname"] == "doodle.mbarclay.org" and cfg["port"] == 4443 and cfg["ca"] == "CA"
    assert cfg["fields"] is fields.TELEMETRY_FIELDS
    assert "NetworkInterface" not in cfg["fields"]      # the v0.10.14 fix stays


def test_send_validates_inputs():
    assert sendconfig.send(vins=[], client_id="c", refresh_token="r", domain="d", region="na",
                           cert_file="/tmp/x", private_key_file="/tmp/k")["ok"] is False
    assert sendconfig.send(vins=["V"], client_id="", refresh_token="r", domain="d", region="na",
                           cert_file="/tmp/x", private_key_file="/tmp/k")["ok"] is False


# --- unknown-field fallback -------------------------------------------------------------------------

import json

import pytest

REAL_400 = '{"response":null,"error":"Unknown field AccessoryRail","error_description":"","txid":"abc"}'


def _roster(*names):
    return {n: {"interval_seconds": 60} for n in names}


def _fake_post(unknown, calls):
    """A `post` that answers HTTP 400 "Unknown field X" for any name in `unknown` still in the payload."""
    def post(payload):
        sent = json.loads(payload)["config"]["fields"]
        calls.append(sorted(sent))
        for n in unknown:
            if n in sent:
                return 400, json.dumps({"response": None, "error": f"Unknown field {n}"})
        return 200, '{"response":{"updated_vehicles":1}}'
    return post


def _run(post, roster, **kw):
    return sendconfig.post_with_fallback(post, vins=["V"], domain="d.org", port=4443, ca_chain="CA",
                                         roster=roster, **kw)


@pytest.mark.parametrize("status,body,expected", [
    (400, REAL_400, "AccessoryRail"),                                      # the real API answer
    (400, '{"error":"unknown field: Foo2"}', "Foo2"),                      # case / colon variation
    (400, '{"error":"Unknown field \\"Bar\\""}', "Bar"),                   # quoted name
    (400, "Unknown field Baz", "Baz"),                                     # not JSON
    (400, '{"error":"Unknown field Evil; rm -rf"}', "Evil"),               # letters/digits only
    (400, '{"error":"Invalid value for field Soc"}', None),                # a different 400
    (400, '{"error":"unauthorized"}', None),
    (401, REAL_400, None), (403, REAL_400, None), (500, REAL_400, None),   # other statuses never match
    (400, "", None), (400, None, None),
])
def test_parse_unknown_field(status, body, expected):
    assert sendconfig.parse_unknown_field(status, body) == expected


def test_one_unknown_field_is_dropped_and_the_send_succeeds():
    calls, logs = [], []
    r = _run(_fake_post({"AccessoryRail"}, calls), _roster("Soc", "AccessoryRail", "Odometer"), log=logs.append)
    assert r["ok"] is True and r["dropped"] == ["AccessoryRail"]
    assert r["sent_fields"] == ["Odometer", "Soc"]
    assert calls == [["AccessoryRail", "Odometer", "Soc"], ["Odometer", "Soc"]]   # second POST lacks it
    assert len(logs) == 1 and "AccessoryRail" in logs[0] and f"1/{sendconfig.MAX_UNKNOWN_DROPS}" in logs[0]


def test_nothing_unknown_is_a_single_post():
    calls = []
    r = _run(_fake_post(set(), calls), _roster("Soc", "Odometer"))
    assert r["ok"] and r["dropped"] == [] and len(calls) == 1


def test_several_unknown_fields_are_dropped_in_sequence():
    calls, logs = [], []
    unknown = ["AccessoryRail", "PowerTransferStatus", "RemoteStartActive"]
    r = _run(_fake_post(set(unknown), calls), _roster("Soc", "Odometer", *unknown), log=logs.append)
    assert r["ok"] and sorted(r["dropped"]) == sorted(unknown)
    assert r["sent_fields"] == ["Odometer", "Soc"] and len(calls) == 4 and len(logs) == 3


def test_drop_cap_gives_up_with_a_clear_error():
    names = [f"Field{i}" for i in range(20)]
    calls = []
    r = _run(_fake_post(set(names), calls), _roster("Soc", *names), max_drops=3)
    assert r["ok"] is False and len(r["dropped"]) == 3 and len(calls) == 4   # 3 drops + the refused 4th POST
    assert "gave up after dropping 3 unknown fields" in r["error"] and "HTTP 400" in r["error"]


def test_default_cap_covers_a_full_unknown_retry():
    """The cap is how many unknown fields one send drops before it gives up. A shorter cap gives up
    and the car keeps its old config, so the fields Tesla does accept never land."""
    names = [f"Field{i}" for i in range(sendconfig.MAX_UNKNOWN_DROPS + 5)]
    r = _run(_fake_post(set(names), []), _roster("Soc", *names))
    assert r["ok"] is False and len(r["dropped"]) == sendconfig.MAX_UNKNOWN_DROPS == 20


# The 1.0.43 additions. None of them are TeslaMate essentials, so an "unknown field" answer may drop them.
NEW_1_0_43 = ("SelfDrivingSoftwareVersion", "DiStatorTempF", "DiStatorTempR", "DiHeatsinkTF", "DiHeatsinkTR",
              "DiInverterTF", "DiInverterTR", "DiMotorCurrentF", "DiMotorCurrentR",
              "DiTorqueActualF", "DiTorqueActualR")


def test_new_fields_can_all_be_dropped_and_essentials_cannot():
    assert set(NEW_1_0_43) <= set(fields.TELEMETRY_FIELDS)
    assert not (set(NEW_1_0_43) & fields.ESSENTIAL_FIELDS)
    assert len(NEW_1_0_43) <= sendconfig.MAX_UNKNOWN_DROPS
    calls = []
    r = _run(_fake_post(set(NEW_1_0_43), calls), _roster("Location", "Soc", *NEW_1_0_43))
    assert r["ok"] is True and sorted(r["dropped"]) == sorted(NEW_1_0_43)
    assert r["sent_fields"] == ["Location", "Soc"]
    refused = _run(lambda p: (400, '{"error":"Unknown field Location"}'), _roster("Location", *NEW_1_0_43))
    assert refused["ok"] is False and refused["dropped"] == []


# Every non-essential roster field whose upstream enum is >= 260. Drive-unit names are older.
POST_260_ENUM = {
    "GpsAccuracyMeters": 260,
    "LifetimeEnergyChargedKwh": 261,
    "BrickSocMinPercent": 262,
    "NominalFullPackEnergyKwh": 263,
    "GradeEstimatePercent": 264,
    "MaxSpeedToReachDestinationMph": 265,
    "SoftwareUpdateAvailable": 266,
    "SoftwareUpdateInProgress": 267,
    "RemoteStartActive": 268,
    "AccessoryRail": 272,
    "PowerTransferStatus": 273,
    "AutomaticEmergencyBrakingState": 274,
    "RollingResistanceCoefficient": 275,
    "LifetimeDcChargeEnergyKwh": 276,
    "SelfDrivingSoftwareVersion": 278,
}

# Every other requested field. A newly added name fails until it is classified here or in POST_260_ENUM.
PRE_260 = frozenset({
    "ACChargingEnergyIn", "ACChargingPower", "BatteryHeaterOn", "BatteryLevel", "CabinOverheatProtectionMode",
    "ChargeAmps", "ChargeCurrentRequest", "ChargeCurrentRequestMax", "ChargeLimitSoc", "ChargePortDoorOpen",
    "ChargePortLatch", "ChargeRateMilePerHour", "ChargerPhases", "ChargerVoltage", "ChargingCableType",
    "ClimateKeeperMode", "CruiseFollowDistance", "CruiseSetSpeed", "DCChargingEnergyIn", "DCChargingPower",
    "DefrostMode", "DestinationLocation", "DestinationName", "DetailedChargeState", "DiHeatsinkTF",
    "DiHeatsinkTR", "DiInverterTF", "DiInverterTR", "DiMotorCurrentF", "DiMotorCurrentR", "DiStatorTempF",
    "DiStatorTempR", "DiTorqueActualF", "DiTorqueActualR", "DoorState", "EnergyRemaining", "EstBatteryRange",
    "ExpectedEnergyPercentAtTripArrival", "FastChargerPresent", "FastChargerType", "FdWindow", "FpWindow",
    "Gear", "GpsHeading", "HvacACEnabled", "HvacFanStatus", "HvacLeftTemperatureRequest", "HvacPower",
    "HvacRightTemperatureRequest", "IdealBatteryRange", "InsideTemp", "LocatedAtFavorite", "LocatedAtHome",
    "LocatedAtWork", "Location", "Locked", "MilesSinceReset", "MilesToArrival", "MinutesToArrival",
    "NotEnoughPowerToHeat", "Odometer", "OutsideTemp", "PackCurrent", "PackVoltage", "PreconditioningEnabled",
    "RatedRange", "RdWindow", "RearDefrostEnabled", "RouteLastUpdated", "RouteTrafficMinutesDelay",
    "RpWindow", "SelfDrivingMilesSinceReset", "SentryMode", "Soc", "SoftwareUpdateDownloadPercentComplete",
    "SoftwareUpdateInstallationPercentComplete", "SoftwareUpdateVersion", "TimeToFullCharge",
    "TpmsHardWarnings", "TpmsPressureFl", "TpmsPressureFr", "TpmsPressureRl", "TpmsPressureRr",
    "TpmsSoftWarnings", "VehicleName", "VehicleSpeed", "Version",
    # 1.0.44: state for the Home Assistant controls (enums 87, 88, 92, 93, 203, 204)
    "SeatHeaterLeft", "SeatHeaterRight", "AutoSeatClimateLeft", "AutoSeatClimateRight",
    "HvacSteeringWheelHeatLevel", "HvacSteeringWheelHeatAuto",
})


def test_every_post_260_nonessential_field_fits_the_drop_cap():
    """Count every non-essential field added after enum 260 against the unknown-field cap."""
    assert set(POST_260_ENUM) <= set(fields.TELEMETRY_FIELDS)
    assert not (set(POST_260_ENUM) & fields.ESSENTIAL_FIELDS)
    assert all(number >= 260 for number in POST_260_ENUM.values())
    assert len(POST_260_ENUM) <= sendconfig.MAX_UNKNOWN_DROPS
    assert set(fields.TELEMETRY_FIELDS) - set(POST_260_ENUM) == PRE_260
    calls = []
    names = tuple(POST_260_ENUM)
    r = _run(_fake_post(set(names), calls), _roster("Location", "Soc", *names))
    assert r["ok"] is True and sorted(r["dropped"]) == sorted(names)
    assert r["sent_fields"] == ["Location", "Soc"] and len(calls) == len(names) + 1


@pytest.mark.parametrize("status,body", [
    (400, '{"error":"Invalid interval for field Soc"}'),    # a different 400
    (401, REAL_400), (403, REAL_400), (500, REAL_400), (502, "Bad gateway"),
])
def test_other_errors_drop_nothing(status, body):
    calls = []
    r = _run(lambda payload: (calls.append(1) or (status, body)), _roster("Soc", "AccessoryRail"))
    assert r["ok"] is False and r["dropped"] == [] and len(calls) == 1
    assert f"HTTP {status}" in r["error"]


def test_network_error_drops_nothing_and_keeps_earlier_drops():
    seen = []

    def post(payload):
        seen.append(1)
        if len(seen) == 1:
            return 400, REAL_400
        raise OSError("connection reset")
    r = _run(post, _roster("Soc", "AccessoryRail"))
    assert r["ok"] is False and r["dropped"] == ["AccessoryRail"] and "connection reset" in r["error"]


def test_unknown_name_not_in_roster_is_not_looped_on():
    calls = []
    r = _run(lambda p: (calls.append(1) or (400, '{"error":"Unknown field Ghost"}')), _roster("Soc", "Odometer"))
    assert r["ok"] is False and r["dropped"] == [] and len(calls) == 1


def test_essential_fields_are_never_dropped():
    calls = []
    r = _run(lambda p: (calls.append(1) or (400, '{"error":"Unknown field Location"}')), _roster("Location", "Gear2"))
    assert r["ok"] is False and r["dropped"] == [] and len(calls) == 1


def test_the_last_remaining_field_is_not_dropped():
    r = _run(lambda p: (400, '{"error":"Unknown field Only"}'), _roster("Only"))
    assert r["ok"] is False and r["dropped"] == []


def test_caller_roster_is_not_mutated():
    roster = _roster("Soc", "AccessoryRail")
    _run(_fake_post({"AccessoryRail"}, []), roster)
    assert set(roster) == {"Soc", "AccessoryRail"}
