"""method_limit.py <cases.json> <method>: after how many seconds sim_session.sh stops a method that hangs. A guard only: no check, no tap's
window and no wait depends on it, and a method it stops has failed.

60 min for a method, 120 for a Gate (up to 69 taps at 57 to 76 s, stopped at 60 min on 2026-12-22). A method of readings and one sweep
beside a card's keys can need more than 50 min when every wait for a planned read takes its longest: those in NEAR have their worst case
and a quarter more. Worst case = taps x the slowest tap SEEN on that kind of card (runs of 2026-12-22: 88 s large, 64 s medium, 91 s
Thermostat) + 3.5 min to start + a wait of 345 s for each 14 min of taps (PlannedReads: due 60 s ahead, 240 s overdue; 45 s until the log
is quiet). The waits make the method longer, so one more read can fall due: 6 min, inside the quarter.
  77  Lights large: 27 taps, COUNTED in its Gate's rows: 40 + 3.5 + 3 waits = 61. Favourites and Activity large: ASSUMED no more taps.
  84  Thermostat: 30 taps, ASSUMED: 46 + 3.5 + 3 waits = 67
  67  Lights medium: 28 taps, COUNTED in its Gate's rows; the other medium cards 30, ASSUMED: 32 + 3.5 + 3 waits = 53
  133 ChargePoint: four cards of 14 taps, ASSUMED, never run: 56 taps at 64 s, 35 s after each for the card's own read, four starts = 107
None of the nine has run whole yet: after its first run its number comes from the time measured."""
import json
import sys

USUAL, GATE = 60, 120
NEAR = {"testNearLightsLarge": 77, "testNearFavouritesLarge": 77, "testNearActivityLarge": 77, "testNearThermoMedium": 84,
        "testNearLightsMedium": 67, "testNearFavouritesMedium": 67, "testNearQuickMedium": 67, "testNearAlarm": 67,
        "testNearChargePoint": 133}
# The other methods beside keys in a full run, looked at one by one: fewer taps, so 60 min hold them. An Edges method taps about ten times.
NEAR_USUAL = {"testNearAlarmArmed", "testNearAlarmMoving", "testNearAlarmOneDoor", "testNearAlarmOneDoorUnlocked", "testNearThermoSmall",
              "testNearActivityMedium", "testNearBatteriesMedium", "testNearCarMedium", "testNearFavouritesUnavailable",
              "testNearQuickUnavailable", "testNearWorking", "testNearAlarmEdges0", "testNearAlarmEdges1", "testNearAlarmArmedEdges0",
              "testNearAlarmArmedEdges1", "testNearAlarmMovingEdges0", "testNearAlarmOneDoorEdges0", "testNearAlarmOneDoorUnlockedEdges0",
              "testNearFavouritesLargeEdges0", "testNearFavouritesMediumEdges0", "testNearLightsLargeEdges0", "testNearLightsMediumEdges0",
              "testNearQuickMediumEdges0", "testNearThermoMediumEdges0", "testNearThermoSmallEdges0",
              # A command or a reload under way beside a key: five cases at most, a case's taps on it 0.35 s apart.
              "testNearAlarmGarageRuns", "testNearAlarmGarageRunsP2", "testNearAlarmArmedGarageRuns", "testNearAlarmArmedGarageRunsP2",
              "testNearAlarmLockRuns", "testNearAlarmArmedLockRuns", "testNearAlarmOneDoorRailRuns", "testNearAlarmOneDoorUnlockedRailRuns",
              "testNearAlarmStop", "testNearAlarmStop2", "testNearAlarmArmTopEdge", "testNearAlarmArmedDisarmTopEdge", "testNearAlarmNoStop", "testNearAlarmArmedNoStop",
              *(f"testNearStampWaits{i}" for i in range(7))}   # ten cases at most, each a reload held 6 s


def seconds(groups, method):
    if any(g.get("alone") for g in groups if g["method"] == method):
        return GATE * 60
    return NEAR.get(method, USUAL) * 60


def unplaced(groups):
    """The methods beside keys of a full run that are in neither list, and the names in a list that a full run doesn't have."""
    full = {g["method"] for g in groups if g["method"].startswith("testNear") and not g.get("proofOnly") and not g.get("alone")}
    return sorted(full ^ (set(NEAR) | NEAR_USUAL)) + sorted(set(NEAR) & NEAR_USUAL)


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as f:
        print(seconds(json.load(f)["groups"], sys.argv[2]))
