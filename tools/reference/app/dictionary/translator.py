"""Find dictionary entries for the text at a cursor position (Yomitan-style scanning)."""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from functools import lru_cache

from .db import DictionaryDB, Frequency, TermEntry, TermRow
from .deinflect import Deinflector, default_deinflector
from .kana import is_japanese, kata_to_hira

MAX_SCAN = 16


@dataclass
class LookupResult:
    entry: TermEntry
    source: str  # the text as it appeared (e.g. 食べなかった)
    deinflected: str  # the dictionary-form key that matched (e.g. 食べる)
    trace: list[str] = field(default_factory=list)  # e.g. ["negative", "-た"]

    @property
    def length(self) -> int:
        return len(self.source)


def scan_text(text: str, start: int, max_len: int = MAX_SCAN) -> str:
    """Return the run of Japanese text starting at `start` (at most max_len chars)."""
    end = start
    while end < len(text) and end - start < max_len and (is_japanese(text[end]) or text[end] in "ー々"):
        end += 1
    return text[start:end]


class Translator:
    def __init__(self, db: DictionaryDB, deinflector: Deinflector | None = None):
        self.db = db
        self.deinflector = deinflector or default_deinflector()
        self._find = lru_cache(maxsize=4096)(self._find_uncached)

    def find_terms(self, text: str) -> list[LookupResult]:
        """All entries matching a prefix of `text`, best first (longest match first)."""
        return list(self._find(text[:MAX_SCAN]))

    def best_length(self, text: str) -> tuple[int, LookupResult | None]:
        res = self.find_terms(text)
        return (res[0].length, res[0]) if res else (0, None)

    def clear_cache(self) -> None:
        self._find.cache_clear()

    # ------------------------------------------------------------------
    def _find_uncached(self, text: str) -> tuple[LookupResult, ...]:
        # (source prefix, deinflection) candidates for every prefix length.
        candidates = []
        for n in range(len(text), 0, -1):
            prefix = text[:n]
            variants = dict.fromkeys([prefix, kata_to_hira(prefix)])
            for v in variants:
                for d in self.deinflector.deinflect(v):
                    candidates.append((prefix, d))
        if not candidates:
            return ()

        keys = list(dict.fromkeys(d.text for _, d in candidates))
        rows: list[TermRow] = []
        for i in range(0, len(keys), 400):
            rows.extend(self.db.lookup_terms(keys[i : i + 400]))
        if not rows:
            return ()
        by_key: dict[str, list[TermRow]] = {}
        for r in rows:
            by_key.setdefault(r.expression, []).append(r)
            if r.reading != r.expression:
                by_key.setdefault(r.reading, []).append(r)

        # group key -> (best source, deinflection, rows)
        groups: dict[tuple, dict] = {}
        for prefix, d in candidates:
            for r in by_key.get(d.text, ()):
                if not self.deinflector.matches(d.conditions, self.deinflector.pos_flags(r.rules)):
                    continue
                gkey = (r.dictionary, r.sequence) if r.sequence else (r.dictionary, r.expression, r.reading)
                g = groups.get(gkey)
                rank = (len(prefix), -len(d.trace))
                if g is None or rank > g["rank"]:
                    groups[gkey] = g = {"rank": rank, "source": prefix, "d": d, "rows": {}}
                if rank == g["rank"]:
                    g["rows"][(r.expression, r.reading, r.score, tuple(r.glossary))] = (r, d.text)

        results = []
        for g in groups.values():
            rows_g = sorted(g["rows"].values(), key=lambda x: -x[0].score)
            # Prefer the headword whose expression (not reading) matched the text.
            exact = [x for x in rows_g if x[0].expression == x[1]]
            head = (exact or rows_g)[0][0]
            entry = TermEntry(
                expression=head.expression,
                reading=head.reading,
                dictionary=head.dictionary,
                rules=head.rules,
                term_tags=head.term_tags,
                score=max(x[0].score for x in rows_g),
                sequence=head.sequence,
            )
            seen = set()
            for r, _ in rows_g:
                if (r.expression, r.reading) != (head.expression, head.reading):
                    continue
                gl = tuple(r.glossary)
                if gl in seen:
                    continue
                seen.add(gl)
                entry.senses.append((r.def_tags, list(r.glossary)))
            if not entry.senses:  # head only had duplicates in other spellings
                entry.senses.append((head.def_tags, list(head.glossary)))
            results.append(
                (bool(exact), LookupResult(entry, g["source"], g["d"].text, list(g["d"].trace)))
            )

        self._attach_meta([r for _, r in results])
        results.sort(
            key=lambda x: (
                -x[1].length,
                len(x[1].trace),
                not x[0],
                _rank_key(x[1].entry),
                -x[1].entry.score,
            )
        )
        return tuple(r for _, r in results)

    def _attach_meta(self, results: list[LookupResult]) -> None:
        exprs = list(dict.fromkeys(r.entry.expression for r in results))
        meta = self.db.lookup_meta(exprs)
        for r in results:
            for dict_title, expr, mode, data in meta:
                if expr != r.entry.expression:
                    continue
                if isinstance(data, dict) and "reading" in data and data["reading"] != r.entry.reading:
                    continue
                if mode == "freq":
                    f = _parse_freq(dict_title, data)
                    if f:
                        r.entry.frequencies.append(f)
                elif mode == "pitch" and isinstance(data, dict):
                    for p in data.get("pitches", []):
                        pos = p.get("position")
                        if isinstance(pos, int) and pos not in r.entry.pitches:
                            r.entry.pitches.append(pos)


def _rank_key(entry: TermEntry) -> tuple[int, int]:
    """Sort key: frequency rank if a frequency dictionary knows the word, else JMdict priority stars."""
    rank = entry.frequency_rank()
    return (rank, 0) if rank is not None else (10**9, -frequency_stars(entry))


def _parse_freq(title: str, data) -> Frequency | None:
    if isinstance(data, dict) and "frequency" in data:
        data = data["frequency"]
    if isinstance(data, (int, float)):
        return Frequency(title, int(data), str(int(data)))
    if isinstance(data, str):
        m = re.match(r"\d+", data)
        return Frequency(title, int(m.group()), data) if m else None
    if isinstance(data, dict) and "value" in data:
        return Frequency(title, int(data["value"]), str(data.get("displayValue", data["value"])))
    return None


def frequency_stars(entry: TermEntry) -> int:
    """0–5 stars, from frequency dictionaries if present, else JMdict priority tags."""
    if entry.frequencies:
        rank = min(f.value for f in entry.frequencies)
        for limit, stars in ((1500, 5), (5000, 4), (15000, 3), (30000, 2)):
            if rank <= limit:
                return stars
        return 1
    tags = entry.term_tags.split()
    for t in tags:
        m = re.fullmatch(r"news(\d+)k", t)
        if m:
            n = int(m.group(1))
            return 5 if n <= 3 else 4 if n <= 8 else 3 if n <= 15 else 2
    if any(t in ("⭐", "ichi", "spec", "P") for t in tags):
        return 2
    return 0
