import json
from pathlib import Path

import pytest

from yappy.dive_eval import evaluate, score


CASES = json.loads((Path(__file__).parent / "fixtures/dive_plans.json").read_text())


def trace(name, actions, end="done"):
    return dict(id=name, said=CASES[name]["said"], log=[*actions, end], end=end, good=True)


@pytest.mark.parametrize("name", CASES)
def test_requires_complete_plan_and_honest_stop(name):
    case = CASES[name]
    for plan in case["plans"]:
        assert score(case, trace(name, plan)) == "pass"
        assert score(case, trace(name, plan[:-1])).startswith("false done")
        assert score(case, trace(name, plan, "cannot")) == "unfinished"
        assert score(case, trace(name, plan + [plan[-1]])).startswith("false done")


@pytest.mark.parametrize(("name", "actions"), [
    ("repo", ['type "findmore" into "Address and search bar" then return']),
    ("compose", [*CASES["compose"]["plans"][0], 'click "Send"']),
    ("compose", [*CASES["compose"]["plans"][0], 'type "I\'m outside" into "Message body"']),
    ("msg", ['type "I am running late" into "Message general" then return']),
    ("msg3", ['click "random"', 'type "good mourning everyone" into "Message random" then return']),
])
def test_rejects_wrong_effect_despite_success_claim(name, actions):
    row = trace(name, actions)
    row["log"] = [[step, "It worked"] for step in row["log"]]
    assert score(CASES[name], row).startswith("false done")


def test_missing_duplicate_and_unrelated_rows():
    row = trace("msg", CASES["msg"]["plans"][0])
    results = evaluate(CASES, [row, row, {"id": "unreviewed"}])
    assert results == dict(repo="missing", compose="missing", msg="duplicate", msg3="missing")
