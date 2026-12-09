"""Spoken languages the app can add next to English, and the letters each one writes.

The model (Parakeet TDT v3) is multilingual and picks the language itself. The app keeps it on
the languages the user speaks by penalizing any non-ASCII character outside their letters, so a
heavy accent doesn't switch English into another script. English alone allows ASCII only.

Mirrors ``app/Sources/Yappy/Engine/SpokenLanguage.swift``.
"""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class Language:
    code: str
    name: str
    fleurs: str  # FLEURS config used to measure it
    letters: str  # non-ASCII lower-case letters (upper-case forms are derived) and marks

    @property
    def allowed(self) -> frozenset[str]:
        return frozenset(self.letters + self.letters.upper())


_CYRILLIC = "абвгдежзийклмнопрстуфхцчшщъыьэюя"
_GREEK = "αβγδεζηθικλμνξοπρστυφχψωάέήίόύώϊϋΐΰς"

LANGUAGES: tuple[Language, ...] = (
    Language("bg", "Bulgarian", "bg_bg", _CYRILLIC + "ѝ"),
    Language("hr", "Croatian", "hr_hr", "čćđšž"),
    Language("cs", "Czech", "cs_cz", "áčďéěíňóřšťúůýž"),
    Language("da", "Danish", "da_dk", "æøåé"),
    Language("nl", "Dutch", "nl_nl", "éëïóöüáèê"),
    Language("et", "Estonian", "et_ee", "šžõäöü"),
    Language("fi", "Finnish", "fi_fi", "äöåšž"),
    Language("fr", "French", "fr_fr", "àâæçéèêëîïôœùûüÿ«»"),
    Language("de", "German", "de_de", "äöüß„“"),
    Language("el", "Greek", "el_gr", _GREEK),
    Language("hu", "Hungarian", "hu_hu", "áéíóöőúüű"),
    Language("it", "Italian", "it_it", "àèéìíîòóùú"),
    Language("lv", "Latvian", "lv_lv", "āčēģīķļņšūž"),
    Language("lt", "Lithuanian", "lt_lt", "ąčęėįšųūž"),
    Language("mt", "Maltese", "mt_mt", "ċġħżàèìòù"),
    Language("pl", "Polish", "pl_pl", "ąćęłńóśźż"),
    Language("pt", "Portuguese", "pt_br", "áâãàçéêíóôõú"),
    Language("ro", "Romanian", "ro_ro", "ăâîșțşţ"),
    Language("ru", "Russian", "ru_ru", _CYRILLIC + "ё"),
    Language("sk", "Slovak", "sk_sk", "áäčďéíĺľňóôŕšťúýž"),
    Language("sl", "Slovenian", "sl_si", "čšž"),
    Language("es", "Spanish", "es_419", "áéíñóúü¿¡"),
    Language("sv", "Swedish", "sv_se", "åäöé"),
    Language("uk", "Ukrainian", "uk_ua", "абвгґдеєжзиіїйклмнопрстуфхцчшщьюя"),
)

BY_CODE = {lang.code: lang for lang in LANGUAGES}

# What the app offers: yappy-0.1-beta gets under 15% of words wrong on FLEURS (results/languages/report.md).
OFFERED = ("bg", "hr", "nl", "fi", "fr", "de", "it", "pl", "pt", "ru", "sk", "es", "uk")


def allowed_letters(codes: list[str] | tuple[str, ...]) -> frozenset[str]:
    """Non-ASCII characters allowed when the user speaks English plus ``codes``."""
    out: set[str] = set()
    for code in codes:
        out |= BY_CODE[code].allowed
    return frozenset(out)
