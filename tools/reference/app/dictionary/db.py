"""SQLite storage for Yomitan-format dictionaries."""
from __future__ import annotations

import json
import sqlite3
import threading
from dataclasses import dataclass, field
from pathlib import Path

SCHEMA = """
CREATE TABLE IF NOT EXISTS dictionaries (
    id INTEGER PRIMARY KEY,
    title TEXT UNIQUE NOT NULL,
    revision TEXT,
    priority INTEGER DEFAULT 0,
    enabled INTEGER DEFAULT 1
);
CREATE TABLE IF NOT EXISTS terms (
    id INTEGER PRIMARY KEY,
    dict_id INTEGER NOT NULL,
    expression TEXT NOT NULL,
    reading TEXT NOT NULL,
    def_tags TEXT,
    rules TEXT,
    score INTEGER,
    glossary TEXT,      -- JSON list[str] (already flattened)
    sequence INTEGER,
    term_tags TEXT
);
CREATE INDEX IF NOT EXISTS terms_expression ON terms(expression);
CREATE INDEX IF NOT EXISTS terms_reading ON terms(reading);
CREATE TABLE IF NOT EXISTS term_meta (
    dict_id INTEGER NOT NULL,
    expression TEXT NOT NULL,
    mode TEXT NOT NULL,  -- freq | pitch | ipa
    data TEXT            -- JSON
);
CREATE INDEX IF NOT EXISTS term_meta_expression ON term_meta(expression);
CREATE TABLE IF NOT EXISTS tags (
    dict_id INTEGER NOT NULL,
    name TEXT NOT NULL,
    category TEXT,
    notes TEXT
);
"""


@dataclass
class TermRow:
    dictionary: str
    expression: str
    reading: str
    def_tags: str
    rules: str
    score: int
    glossary: list[str]
    sequence: int
    term_tags: str


@dataclass
class Frequency:
    dictionary: str
    value: int
    display: str


@dataclass
class TermEntry:
    """All senses of one word (grouped by dictionary + sequence)."""

    expression: str
    reading: str
    dictionary: str
    rules: str
    term_tags: str
    senses: list[tuple[str, list[str]]] = field(default_factory=list)  # (pos tags, glosses)
    frequencies: list[Frequency] = field(default_factory=list)
    pitches: list[int] = field(default_factory=list)
    score: int = 0
    sequence: int = 0  # JMdict entry id: the same for every spelling of a word

    @property
    def word_id(self) -> tuple[str, int] | None:
        return (self.dictionary, self.sequence) if self.sequence else None

    def frequency_rank(self) -> int | None:
        return min((f.value for f in self.frequencies), default=None)


class DictionaryDB:
    def __init__(self, path: Path):
        self.path = path
        self._local = threading.local()
        with self._conn() as c:
            c.executescript(SCHEMA)

    def _conn(self) -> sqlite3.Connection:
        conn = getattr(self._local, "conn", None)
        if conn is None:
            conn = sqlite3.connect(self.path)
            conn.execute("PRAGMA journal_mode=WAL")
            self._local.conn = conn
        return conn

    # ---- management ----
    def dictionaries(self) -> list[dict]:
        rows = self._conn().execute(
            "SELECT id, title, revision, priority, enabled FROM dictionaries ORDER BY priority DESC, id"
        ).fetchall()
        return [dict(zip(("id", "title", "revision", "priority", "enabled"), r)) for r in rows]

    def has_dictionary(self, title: str) -> bool:
        return self._conn().execute("SELECT 1 FROM dictionaries WHERE title=?", (title,)).fetchone() is not None

    def delete_dictionary(self, dict_id: int) -> None:
        c = self._conn()
        with c:
            for t in ("terms", "term_meta", "tags"):
                c.execute(f"DELETE FROM {t} WHERE dict_id=?", (dict_id,))
            c.execute("DELETE FROM dictionaries WHERE id=?", (dict_id,))

    def set_enabled(self, dict_id: int, enabled: bool) -> None:
        with self._conn() as c:
            c.execute("UPDATE dictionaries SET enabled=? WHERE id=?", (int(enabled), dict_id))

    def is_empty(self) -> bool:
        return self._conn().execute("SELECT 1 FROM terms LIMIT 1").fetchone() is None

    # ---- lookup ----
    def lookup_terms(self, keys: list[str]) -> list[TermRow]:
        if not keys:
            return []
        keys = list(dict.fromkeys(keys))
        ph = ",".join("?" * len(keys))
        sql = f"""
            SELECT d.title, t.expression, t.reading, t.def_tags, t.rules, t.score, t.glossary, t.sequence, t.term_tags
            FROM terms t JOIN dictionaries d ON d.id = t.dict_id
            WHERE d.enabled = 1 AND (t.expression IN ({ph}) OR t.reading IN ({ph}))
            ORDER BY d.priority DESC, t.score DESC
        """
        rows = self._conn().execute(sql, keys + keys).fetchall()
        return [
            TermRow(r[0], r[1], r[2], r[3] or "", r[4] or "", r[5] or 0, json.loads(r[6]), r[7] or 0, r[8] or "")
            for r in rows
        ]

    def lookup_meta(self, expressions: list[str]) -> list[tuple[str, str, str, dict | int | str]]:
        if not expressions:
            return []
        ph = ",".join("?" * len(expressions))
        rows = self._conn().execute(
            f"""SELECT d.title, m.expression, m.mode, m.data FROM term_meta m
                JOIN dictionaries d ON d.id = m.dict_id
                WHERE d.enabled = 1 AND m.expression IN ({ph})""",
            expressions,
        ).fetchall()
        return [(r[0], r[1], r[2], json.loads(r[3])) for r in rows]

    def word_ids(self, terms: list[str]) -> dict[str, set[tuple[str, int]]]:
        """Map each term to the (dictionary, sequence) ids of the words it is a spelling of.

        A kana-only term also matches entries by reading, but only when that reading belongs to a
        single word (so a known かえる doesn't mark every homophone as known).
        """
        out: dict[str, set[tuple[str, int]]] = {}
        conn = self._conn()
        for i in range(0, len(terms), 400):
            chunk = terms[i : i + 400]
            ph = ",".join("?" * len(chunk))
            rows = conn.execute(
                f"""SELECT d.title, t.expression, t.reading, t.sequence FROM terms t
                    JOIN dictionaries d ON d.id = t.dict_id
                    WHERE t.sequence != 0 AND (t.expression IN ({ph}) OR t.reading IN ({ph}))""",
                chunk + chunk,
            ).fetchall()
            by_reading: dict[str, set[tuple[str, int]]] = {}
            for title, expr, reading, seq in rows:
                out.setdefault(expr, set()).add((title, seq))
                by_reading.setdefault(reading, set()).add((title, seq))
            for term in chunk:
                if term not in out and term in by_reading and len(by_reading[term]) == 1:
                    out[term] = set(by_reading[term])
        return out

    def exists(self, key: str) -> bool:
        return (
            self._conn()
            .execute("SELECT 1 FROM terms WHERE expression=? OR reading=? LIMIT 1", (key, key))
            .fetchone()
            is not None
        )
