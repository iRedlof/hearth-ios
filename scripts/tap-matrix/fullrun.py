#!/usr/bin/env python3
"""Which groups of cases.json a full run makes: one rule for the planner (ci_plan.py) and for what may not vanish (vanished.py).
run.sh has the same line in its own picker; test_ci.sh holds the two to the same methods."""


def in_full_run(group):
    """Not a probe (an experiment, made only by name) and not one of the near-key proof's repeats."""
    return group.get("surface") != "probe" and not group.get("proofOnly")
