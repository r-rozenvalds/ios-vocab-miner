"""Import Yomitan-format dictionary zips into DictionaryDB."""
from __future__ import annotations

import json
import re
import zipfile
from collections.abc import Callable
from pathlib import Path

from .db import DictionaryDB


class ImportError_(Exception):
    pass


def _text(node) -> str:
    """Flatten Yomitan structured content to plain text."""
    if node is None:
        return ""
    if isinstance(node, str):
        return node
    if isinstance(node, list):
        return "".join(_text(n) for n in node)
    if isinstance(node, dict):
        tag = node.get("tag")
        if tag == "br":
            return "\n"
        if tag in ("img", "rt", "rp"):
            return ""
        inner = _text(node.get("content"))
        if tag in ("li", "div", "p", "tr"):
            return inner + "\n"
        if tag in ("td", "th"):
            return inner + " "
        return inner
    return str(node)


def _find_by_data(node, key: str, value: str, out: list) -> None:
    if isinstance(node, list):
        for n in node:
            _find_by_data(n, key, value, out)
    elif isinstance(node, dict):
        data = node.get("data") or {}
        if data.get(key) == value:
            out.append(node)
            return
        _find_by_data(node.get("content"), key, value, out)


def _children(node, tag: str) -> list:
    content = node.get("content")
    items = content if isinstance(content, list) else [content]
    return [i for i in items if isinstance(i, dict) and i.get("tag") == tag]


def flatten_glossary(glossary: list) -> list[str]:
    out: list[str] = []
    for g in glossary:
        if isinstance(g, str):
            out.append(g)
        elif isinstance(g, dict) and g.get("type") == "text":
            out.append(g.get("text", ""))
        elif isinstance(g, dict) and g.get("type") == "structured-content":
            found: list = []
            _find_by_data(g.get("content"), "content", "glossary", found)
            if found:
                for node in found:
                    lis = _children(node, "li")
                    out.extend(_text(li).strip() for li in lis) if lis else out.append(_text(node).strip())
            else:
                out.extend(line.strip() for line in _text(g.get("content")).split("\n") if line.strip())
        elif isinstance(g, list):  # deinflection-style entries [term, [rules]]
            continue
    return [re.sub(r"\s+", " ", s).strip() for s in out if s and s.strip()]


def import_zip(
    db: DictionaryDB,
    zip_path: Path,
    progress: Callable[[int, int], None] | None = None,
    priority: int = 0,
) -> str:
    """Import a Yomitan dictionary zip. Returns its title."""
    with zipfile.ZipFile(zip_path) as z:
        names = z.namelist()
        if "index.json" not in names:
            raise ImportError_(f"{zip_path.name} is not a Yomitan dictionary (no index.json)")
        index = json.loads(z.read("index.json"))
        title = index.get("title") or zip_path.stem
        if db.has_dictionary(title):
            return title
        fmt = int(index.get("format") or index.get("version") or 3)
        banks = sorted(
            (n for n in names if re.match(r"(term|term_meta|tag)_bank_\d+\.json$", n)),
            key=lambda n: (n.split("_bank_")[0], int(re.search(r"(\d+)\.json$", n).group(1))),
        )
        conn = db._conn()
        with conn:
            cur = conn.execute(
                "INSERT INTO dictionaries(title, revision, priority) VALUES (?,?,?)",
                (title, index.get("revision", ""), priority),
            )
            dict_id = cur.lastrowid
            for i, name in enumerate(banks):
                rows = json.loads(z.read(name))
                if name.startswith("term_bank"):
                    batch = []
                    for e in rows:
                        if fmt == 1:
                            expr, reading, def_tags, rules, score, *gloss = e
                            seq, term_tags = 0, ""
                        else:
                            expr, reading, def_tags, rules, score, gloss, seq, term_tags = e[:8]
                        batch.append(
                            (
                                dict_id,
                                expr,
                                reading or expr,
                                def_tags or "",
                                rules or "",
                                score or 0,
                                json.dumps(flatten_glossary(gloss), ensure_ascii=False),
                                seq or 0,
                                term_tags or "",
                            )
                        )
                    conn.executemany(
                        "INSERT INTO terms(dict_id, expression, reading, def_tags, rules, score, glossary, sequence, term_tags)"
                        " VALUES (?,?,?,?,?,?,?,?,?)",
                        batch,
                    )
                elif name.startswith("term_meta_bank"):
                    conn.executemany(
                        "INSERT INTO term_meta(dict_id, expression, mode, data) VALUES (?,?,?,?)",
                        [(dict_id, e[0], e[1], json.dumps(e[2], ensure_ascii=False)) for e in rows],
                    )
                elif name.startswith("tag_bank"):
                    conn.executemany(
                        "INSERT INTO tags(dict_id, name, category, notes) VALUES (?,?,?,?)",
                        [(dict_id, t[0], t[1], t[3] if len(t) > 3 else "") for t in rows],
                    )
                if progress:
                    progress(i + 1, len(banks))
        return title


def zip_title(zip_path: Path) -> str:
    with zipfile.ZipFile(zip_path) as z:
        return json.loads(z.read("index.json")).get("title") or zip_path.stem


def missing_bundled(db: DictionaryDB, folder: Path) -> list[Path]:
    """Bundled dictionary zips that aren't imported yet."""
    out = []
    for z in sorted(folder.glob("*.zip")):
        try:
            if not db.has_dictionary(zip_title(z)):
                out.append(z)
        except (OSError, KeyError, ValueError, zipfile.BadZipFile):
            continue
    return out


def import_bundled(db: DictionaryDB, folder: Path, progress=None) -> list[str]:
    """Import every bundled zip that isn't in the database yet. Returns the imported titles."""
    titles = []
    for z in missing_bundled(db, folder):
        titles.append(import_zip(db, z, progress))
    return titles
