"""How long each tapped tile took to draw its new state after its command (the harness's `tile` facts).

A tile fails only after 15 s (TapMatrix.tileLimit); one over SLOW is listed here though it passed.
Usage: tile_times.py <results.jsonl> [method]"""
import json
import sys

SLOW = 5.0


def tile_times(results):
    """One entry for each followed tile, the slowest first; `seconds` None: never drawn within the limit."""
    out = [dict({k: r.get(k) for k in ("group", "row", "target", "result")}, seconds=r["facts"]["tile"].get("seconds"),
                notYet=r["facts"]["tile"].get("notYet")) for r in results if (r.get("facts") or {}).get("tile")]
    return sorted(out, key=lambda t: -(float("inf") if t["seconds"] is None else t["seconds"]))


def lines(times):
    if not times:
        return []
    drawn = [t["seconds"] for t in times if t["seconds"] is not None]
    slow = [t for t in times if t["seconds"] is None or t["seconds"] > SLOW]
    said = f", {min(drawn):.1f} to {max(drawn):.1f} s after the command" if drawn else ""
    return [f"tiles: {len(drawn)} of {len(times)} drew their new state{said}; {len(slow)} over {SLOW:.0f} s"] + [
        f"  SLOW TILE {t['group']} {t['target']}: " + ("not drawn in time" if t["seconds"] is None else f"{t['seconds']:.1f} s") for t in slow]


if __name__ == "__main__":
    got = []
    with open(sys.argv[1], encoding="utf-8") as f:
        for x in f:
            try:
                got.append(json.loads(x))
            except ValueError:
                pass   # a cut line is method_results.py's and record.py's to refuse; this only lists times
    print("\n".join(lines(tile_times([r for r in got if len(sys.argv) < 3 or r.get("method") == sys.argv[2]]))))
