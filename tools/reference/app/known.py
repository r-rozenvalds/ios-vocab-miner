"""Known-word status lookups shared by the overlay, popup, transcript and coverage stats."""
from __future__ import annotations

from dataclasses import dataclass, field

from .dictionary.db import DictionaryDB
from .subtitles.tokenizer import Token, is_vocabulary

_ORDER = {"mature": 3, "learning": 2, "new": 1}


@dataclass
class KnownWords:
    by_term: dict[str, str] = field(default_factory=dict)  # term as written in Anki -> status
    by_id: dict[tuple[str, int], str] = field(default_factory=dict)  # dictionary word id -> status
    mined: set[str] = field(default_factory=set)  # mined this session (expressions)

    def status(self, expression: str, text: str = "", word_id: tuple[str, int] | None = None) -> str | None:
        if expression in self.mined:
            return "mined"
        st = self.by_term.get(expression) or (self.by_term.get(text) if text else None)
        if st is None and word_id is not None:
            st = self.by_id.get(word_id)
        return st

    def token_status(self, t: Token) -> str | None:
        if not is_vocabulary(t):
            return None
        return self.status(t.expression, t.text, t.word_id)

    def __len__(self) -> int:
        return len(self.by_term)


def build_word_ids(dict_db: DictionaryDB, by_term: dict[str, str]) -> dict[tuple[str, int], str]:
    """Spread each known term's status to every spelling of the same dictionary word."""
    ids = dict_db.word_ids(list(by_term))
    out: dict[tuple[str, int], str] = {}
    for term, status in by_term.items():
        for wid in ids.get(term, ()):
            if _ORDER.get(status, 0) > _ORDER.get(out.get(wid, ""), 0):
                out[wid] = status
    return out


@dataclass
class Coverage:
    words: int = 0  # word tokens counted
    known: int = 0
    unknown_unique: int = 0
    i1_lines: int = 0

    @property
    def percent(self) -> float:
        return 100.0 * self.known / self.words if self.words else 0.0

    def summary(self) -> str:
        if not self.words:
            return ""
        return (f"Known {self.percent:.0f}% of words · {self.unknown_unique} unknown words · "
                f"{self.i1_lines} i+1 lines")
