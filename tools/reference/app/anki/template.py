"""Field templates: "{placeholder}" substitution producing HTML that matches the hiyou cards."""
from __future__ import annotations

import html
import re
from dataclasses import dataclass, field

from ..dictionary.db import TermEntry
from ..dictionary.kana import furigana_anki
from ..dictionary.translator import frequency_stars

PLACEHOLDERS = [
    "expression", "reading", "furigana", "explanation", "glossary", "glossary-first", "stars",
    "sentence", "sentence-plain", "sentence-translation", "screenshot", "word-audio", "sentence-audio",
    "source", "timestamp", "pitch", "frequency",
]


@dataclass
class CardData:
    entry: TermEntry
    sentence: str  # plain text, "\n" = line break
    word_start: int  # offset of the matched word in `sentence`
    word_len: int
    translation: str = ""
    screenshot_file: str = ""  # Anki media filename
    word_audio_file: str = ""
    sentence_audio_file: str = ""
    source: str = ""
    timestamp_ms: int = 0
    extra: dict[str, str] = field(default_factory=dict)


def _esc(s: str) -> str:
    return html.escape(s, quote=False)


def sentence_html(sentence: str, start: int, length: int) -> str:
    before, word, after = sentence[:start], sentence[start : start + length], sentence[start + length :]
    out = _esc(before) + (f"<strong>{_esc(word)}</strong>" if word else "") + _esc(after)
    return out.replace("\n", "<br>")


def glossary_html(entry: TermEntry) -> str:
    return "".join(f"<p>∙ {_esc('; '.join(glosses))}</p>" for _, glosses in entry.senses)


def explanation_html(entry: TermEntry) -> str:
    head = _esc(entry.expression)
    if entry.reading and entry.reading != entry.expression:
        head += f" ({_esc(entry.reading)})"
    stars = frequency_stars(entry)
    if stars:
        head += " " + "★" * stars
    return f"<p>{head}</p>" + glossary_html(entry)


def format_timestamp(ms: int) -> str:
    s = max(0, ms) // 1000
    return f"{s // 3600}:{s // 60 % 60:02d}:{s % 60:02d}" if s >= 3600 else f"{s // 60}:{s % 60:02d}"


def values(card: CardData) -> dict[str, str]:
    e = card.entry
    v = {
        "expression": _esc(e.expression),
        "reading": _esc(e.reading),
        "furigana": _esc(furigana_anki(e.expression, e.reading)),
        "explanation": explanation_html(e),
        "glossary": glossary_html(e),
        "glossary-first": _esc("; ".join(e.senses[0][1])) if e.senses else "",
        "stars": "★" * frequency_stars(e),
        "sentence": sentence_html(card.sentence, card.word_start, card.word_len),
        "sentence-plain": _esc(card.sentence).replace("\n", "<br>"),
        "sentence-translation": _esc(card.translation).replace("\n", " "),
        "screenshot": f'<img src="{card.screenshot_file}">' if card.screenshot_file else "",
        "word-audio": f"[sound:{card.word_audio_file}]" if card.word_audio_file else "",
        "sentence-audio": f"[sound:{card.sentence_audio_file}]" if card.sentence_audio_file else "",
        "source": _esc(card.source),
        "timestamp": format_timestamp(card.timestamp_ms),
        "pitch": ", ".join(f"[{p}]" for p in e.pitches),
        "frequency": str(e.frequency_rank() or ""),
    }
    v.update(card.extra)
    return v


_PH = re.compile(r"\{([a-z\-]+)\}")


def render(template: str, vals: dict[str, str]) -> str:
    return _PH.sub(lambda m: vals.get(m.group(1), m.group(0)), template)


def render_fields(mapping: dict[str, str], card: CardData) -> dict[str, str]:
    vals = values(card)
    return {name: render(tpl, vals) for name, tpl in mapping.items()}
