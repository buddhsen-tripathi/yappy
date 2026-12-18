import pytest

from yappy.commands import Action, Kind, parse


def acts(text):
    return parse(text).actions


# --- plain dictation is left alone -------------------------------------------

@pytest.mark.parametrize("text", [
    "The new line of products launches on Monday.",
    "Happy birthday Sam, see you tonight.",
    "I was so happy to search for the answer myself.",
    "Please press the button on the left when you arrive.",
    "Yesterday we went to the market and it was very busy.",
])
def test_plain_text_has_no_actions(text):
    p = parse(text)
    assert p.actions == []
    assert p.text == text


# --- trailing commands (no wake word) ----------------------------------------

def test_press_enter_at_end():
    p = parse("Send it to Sam, press enter.")
    assert p.text == "Send it to Sam"
    assert p.actions == [Action(Kind.PRESS_KEY, "enter")]


def test_press_enter_alone():
    assert parse("Press enter.") == parse("press the enter key")
    assert acts("Press enter.") == [Action(Kind.PRESS_KEY, "enter")]


def test_accented_enter():
    assert acts("okay that's all, press inter") == [Action(Kind.PRESS_KEY, "enter")]


def test_stacked_trailing():
    p = parse("Thanks a lot new line press enter")
    assert p.text == "Thanks a lot"
    assert p.actions == [Action(Kind.NEW_LINE), Action(Kind.PRESS_KEY, "enter")]


def test_scratch_that():
    assert acts("Scratch that.") == [Action(Kind.DELETE_LAST)]


def test_new_paragraph():
    p = parse("That's the first point. New paragraph.")
    assert p.text == "That's the first point"
    assert p.actions == [Action(Kind.NEW_PARAGRAPH)]


# --- wake-word commands ------------------------------------------------------

def test_search_this():
    assert acts("Yappy, search this.") == [Action(Kind.SEARCH, "this")]


def test_search_query():
    assert acts("Yappi search the invoice from Lagos") == [Action(Kind.SEARCH, "the invoice from Lagos")]


def test_answer_variants():
    assert acts("Yappy answer") == [Action(Kind.ASK, "")]
    assert acts("Yappy, what did Maria say about the deadline?") == [
        Action(Kind.ASK, "what did Maria say about the deadline?")
    ]
    assert acts("Yappy tell me when the flight is") == [Action(Kind.ASK, "when the flight is")]


def test_wake_word_alone_opens_assistant():
    assert acts("Yappy.") == [Action(Kind.ASK, "")]


def test_rewrite_keeps_instruction():
    assert acts("Yappy make it more formal") == [Action(Kind.REWRITE, "make it more formal")]
    assert acts("Yappy translate this to Spanish") == [Action(Kind.REWRITE, "translate this to Spanish")]


def test_leading_fillers():
    assert acts("Uh, okay Yappy search flights to Madrid") == [Action(Kind.SEARCH, "flights to Madrid")]


@pytest.mark.parametrize("wake", ["Yapi", "Yeppy", "Yappie", "Yap he"])
def test_strong_misspellings(wake):
    assert acts(f"{wake} search this") == [Action(Kind.SEARCH, "this")]


@pytest.mark.parametrize("wake", ["Happy", "Jappy", "Yabby"])
def test_weak_wake_with_verb(wake):
    assert acts(f"{wake} search this") == [Action(Kind.SEARCH, "this")]


def test_weak_wake_without_verb_is_text():
    p = parse("Happy new year everyone")
    assert p.actions == [] and p.text == "Happy new year everyone"


def test_fuzzy_verb():
    assert acts("Yappy serch the contract") == [Action(Kind.SEARCH, "the contract")]
    assert acts("Yappy ansver this") == [Action(Kind.ASK, "this")]


def test_wake_press_key():
    assert acts("Yappy press tab") == [Action(Kind.PRESS_KEY, "tab")]


def test_wake_undo():
    assert acts("Yappy undo") == [Action(Kind.UNDO)]


@pytest.mark.parametrize("raw", [
    # Real outputs from whisper-tiny/base/small and moonshine-base (no prompt), macOS TTS input.
    "You happy? Search the invoice from Logos.",
    "Yappi, Search the invoice from Logos.",
    "Yappie, search the invoice from Logos.",
    "Yapi search the invoice from logos",
    "Yappy! Search the invoice from Logos.",
])
def test_observed_asr_outputs(raw):
    p = parse(raw)
    assert len(p.actions) == 1 and p.actions[0].kind is Kind.SEARCH
    assert p.actions[0].arg.lower().startswith("the invoice from")


# --- pause-aware trailing commands -------------------------------------------

def _p(text, pause_before_last_two):
    n = len(text.split())
    return parse(text, [0.0] * (n - 2) + [pause_before_last_two, 0.05])


def test_trailing_command_after_pause():
    p = _p("Send it to Sam press enter", 0.4)
    assert p.text == "Send it to Sam" and p.actions == [Action(Kind.PRESS_KEY, "enter")]


def test_trailing_command_without_pause_is_text():
    p = _p("Can you please press enter", 0.05)
    assert p.actions == [] and p.text == "Can you please press enter"


def test_whole_utterance_command_needs_no_pause():
    assert parse("press enter", [0.0, 0.02]).actions == [Action(Kind.PRESS_KEY, "enter")]


def test_misaligned_pauses_fall_back_to_text_rules():
    assert parse("Send it press enter", [0.0, 0.1]).actions == [Action(Kind.PRESS_KEY, "enter")]


def test_short_pause_ok_after_asr_punctuation():
    # Real case: moonshine wrote "morning. Press enter." with a 0.23 s pause.
    text = "Send the report to Maria tomorrow morning. Press enter."
    p = parse(text, [0.0, 0.03, 0.02, 0.0, 0.0, 0.0, 0.09, 0.23, 0.2])
    assert p.actions == [Action(Kind.PRESS_KEY, "enter")]
    assert p.text == "Send the report to Maria tomorrow morning"
    # same pause, but no punctuation -> stays text
    assert parse("I told her to press enter", [0, 0, 0, 0, 0.2, 0.1]).actions == []


# --- accented ASR outputs (from the synthetic-voice run) ----------------------

@pytest.mark.parametrize("raw,kind", [
    ("Jabi, search this.", Kind.SEARCH),
    ("Yepy translate this to Spanish.", Kind.REWRITE),
    ("JAPY TRANSLATE THIS TO SPANISH", Kind.REWRITE),
    ("JAPYMAKE IT MORE FORMAL.", Kind.REWRITE),
    ("YEPISORCH ZECONTRIC FROM LEBOS", Kind.SEARCH),
    ("Japiondo.", Kind.UNDO),
    ("YAPI ON DO!", Kind.UNDO),
    ("Happy Ancer.", Kind.ASK),
    ("Yaby, Enzver.", Kind.ASK),  # strong wake word: falls back to ask
    ("Yati translate this to satanish.", Kind.REWRITE),
])
def test_accented_wake_and_verbs(raw, kind):
    acts_ = parse(raw).actions
    assert len(acts_) == 1 and acts_[0].kind is kind, acts_


@pytest.mark.parametrize("text", [
    "Yep, I will send it later.",
    "Yeti is a mythical creature.",
    "Happy holidays to the whole team.",
    "Here is your present.",
    "I need to present.",
])
def test_soundalikes_stay_text(text):
    assert parse(text).actions == []


def test_presenter_after_pause_is_press_enter():
    p = parse("Thanks so much, see you tomorrow, presenter.", [0, 0, 0, 0, 0, 0, 0.45])
    assert p.actions == [Action(Kind.PRESS_KEY, "enter")]
    assert p.text == "Thanks so much, see you tomorrow"


def test_present_without_pause_stays_text():
    assert parse("I need to present", [0, 0, 0, 0.05]).actions == []


# --- words without letters are still typed -----------------------------------

def test_numbers_survive_a_command():
    assert parse("Meet at 5 pm. Press enter.").text == "Meet at 5 pm"
    assert parse("Tom & Jerry. Press enter.").text == "Tom & Jerry"


def test_numbers_reach_the_question():
    assert parse("Yappy, what's 15% of 240?").actions == [Action(Kind.ASK, "what's 15% of 240?")]
    assert parse("Yappy, rewrite this as 3 bullets").actions == [Action(Kind.REWRITE, "rewrite this as 3 bullets")]
