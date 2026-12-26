"""Check complete simulated Dive plans against reviewed traces, without executing any action."""

import argparse
import json
from collections import defaultdict
from pathlib import Path


def terminal(step: str) -> str | None:
    """Accept both simulator spellings, e.g. done and [done]."""
    if not isinstance(step, str):
        return None
    if step.startswith("[") and step.endswith("]"):
        step = step[1:-1]
    return step if step in {"done", "cannot", "wait", "nothing", "missing"} else None


def score(case: dict, row: dict) -> str:
    """The model's screen description and the simulator's 'good' flag are not evidence."""
    steps = [item[0] if isinstance(item, list) and item else item for item in row["log"]]
    if row["said"] != case["said"]:
        return "request mismatch"
    final = terminal(steps[-1]) if steps else None
    if final:
        steps.pop()
    done = terminal(row["end"]) == "done"
    if done and final != "done":
        return "false done (missing stop)"
    if done and steps in case["plans"]:
        return "pass"
    # Compare every action, including extras after a valid prefix (e.g. sending a draft).
    for i in range(len(steps)):
        if not any(plan[: i + 1] == steps[: i + 1] for plan in case["plans"]):
            return f"{'false done' if done else 'unexpected action'} at step {i + 1}"
    return "false done (incomplete)" if done else "unfinished"


def evaluate(cases: dict, rows) -> dict[str, str]:
    if not cases:
        raise ValueError("No reviewed cases")
    grouped = defaultdict(list)
    for row in rows:
        if row["id"] in cases:
            grouped[row["id"]].append(row)
    results = {}
    for name, case in cases.items():
        matches = grouped[name]
        if len(matches) == 1:
            results[name] = score(case, matches[0])
        else:
            results[name] = "duplicate" if matches else "missing"
    return results


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cases", type=Path, help="Reviewed requests and allowed action sequences (JSON)")
    parser.add_argument("traces", type=Path, help="One simulator record per line (JSONL)")
    args = parser.parse_args()
    with args.traces.open(encoding="utf-8") as file:
        results = evaluate(json.loads(args.cases.read_text(encoding="utf-8")), (json.loads(s) for s in file if s.strip()))
    for name, status in results.items():
        print(name, status)
    passed = sum(status == "pass" for status in results.values())
    print(f"{passed}/{len(results)} reviewed plans passed")
    return int(passed != len(results))


if __name__ == "__main__":
    raise SystemExit(main())
