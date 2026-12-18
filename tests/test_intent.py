import json

from yappy.intent import eval as ev
from yappy.intent import seed
from yappy.intent.schema import (
    Action,
    Edit,
    Example,
    Gold,
    from_json,
    load,
    render,
    to_json,
    validate,
)


def ex(words, text, edits=(), actions=(), route="dictate", **kw):
    return Example(id="t", family="test", source="test", words=words.split(),
                   gold=Gold(route, text, list(edits), list(actions)), **kw)


def test_render_applies_each_op():
    words = "um, see you tuesday thumbs up emoji. press enter.".split()
    edits = [Edit("delete", (0, 1)), Edit("case", (1, 2), "upper"), Edit("case", (3, 4), "upper"),
             Edit("replace", (4, 7), "👍"), Edit("punct", (6, 7), ""), Edit("delete", (7, 9))]
    assert render(words, edits) == "See you Tuesday 👍"


def test_punctuation_symbols_join_the_word_before():
    words = "Let me think dot dot dot okay.".split()
    assert render(words, [Edit("replace", (3, 6), "…")]) == "Let me think… okay."
    assert render(["Question", "mark."], [Edit("replace", (0, 2), "?")]) == "?"


def test_validate_catches_disagreement_and_bad_spans():
    assert validate(ex("Hello there.", "Hello there.")) == []
    assert "render" in validate(ex("Hello there.", "Hello."))[0]
    assert any("outside" in p for p in validate(ex("Hi", "", [Edit("delete", (0, 2))])))
    assert any("previous" in p for p in validate(ex("Make it four.", "", [Edit("delete", (0, 3))],
                                                    [Action("fix", old="three", new="four")], route="correct")))
    assert any("pause_ms" in p for p in validate(ex("a b", "a b", pause_ms=[0.0])))


def test_json_round_trip_keeps_router_only_examples():
    e = ex("Send it press enter", "Send it", [Edit("delete", (2, 4))], [Action("press_key", "enter")],
           route="command", app=None)
    d = json.loads(json.dumps(to_json(e)))
    assert d["app"] is None and "previous" not in d
    assert from_json(d) == e


def test_alignment_keeps_the_later_copy_of_a_repeated_word():
    words = "We need the blue, I mean the red folder.".split()
    assert seed.align(words, "We need the red folder.") == [Edit("delete", (2, 6))]


def test_alignment_reads_symbols_only_when_words_dont_fit():
    words = "What's a question mark called in Spanish?".split()
    assert seed.align(words, " ".join(words)) == []
    assert seed.align("Sounds good thumbs up emoji. Press enter.".split(), "Sounds good 👍") == [
        Edit("replace", (2, 5), "👍"), Edit("punct", (4, 5), ""), Edit("delete", (5, 7))]
    assert seed.align("Hello there.".split(), "Goodbye.") is None


def test_seed_file_is_valid_and_current():
    examples = load(seed.OUT)
    assert len(examples) > 200
    assert all(validate(e) == [] for e in examples)
    built, skipped = seed.fixtures()
    assert skipped == []
    assert [to_json(e) for e in built + seed.intended()] == [to_json(e) for e in examples], \
        "rerun: uv run python -m yappy.intent.seed"


def test_scorer_counts_unintended_actions_and_lost_words():
    gold = [ex("Thanks. Send it.", "Thanks.", [Edit("delete", (1, 3))], [Action("send", "enter")], route="command"),
            ex("See you soon.", "See you soon.")]
    gold[1].id = "u"
    preds = {"t": {"text": "Thanks.", "actions": [{"kind": "send", "arg": "enter"}]},
             "u": {"text": "See you", "actions": [{"kind": "press_key", "arg": "enter"}]}}
    t = ev.score(gold, preds)["all"]
    assert (t.n, t.exact, t.unintended, t.missed, t.lost) == (2, 1, 1, 0, 1)


def test_fixes_compare_by_the_text_they_leave():
    gold = ex("Make it four.", "", [Edit("delete", (0, 3))], [Action("fix", "Make it four", old="three", new="four")],
              route="correct", previous="We need three chairs.")
    same = {"t": {"text": "", "actions": [{"kind": "fix", "arg": "", "old": "three chairs", "new": "four chairs"}]}}
    deferred = {"t": {"text": "", "actions": [{"kind": "fix", "arg": "Make it four"}]}}
    assert ev.score([gold], same)["all"].exact == 1
    t = ev.score([gold], deferred)["all"]
    assert (t.exact, t.unintended, t.missed) == (0, 0, 1)
