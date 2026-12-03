"""Build dictionary.db from the Yomitan zips in data/dictionaries, with the desktop app's importer.

    python tools/build_dictionary.py build/dictionary.db

Same result as desktop Kagayaku's first-run import (bundled zips in file-name order, priority 0), as a single
file without WAL sidecars, ready to ship in the app.
"""
from __future__ import annotations

import sqlite3
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools" / "reference"))

from app.dictionary.db import DictionaryDB  # noqa: E402
from app.dictionary.importer import import_bundled  # noqa: E402


def main() -> None:
    out = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build" / "dictionary.db")
    out.parent.mkdir(parents=True, exist_ok=True)
    for p in (out, out.with_name(out.name + "-wal"), out.with_name(out.name + "-shm")):
        p.unlink(missing_ok=True)
    t = time.time()
    db = DictionaryDB(out)
    titles = import_bundled(db, ROOT / "data" / "dictionaries", lambda i, n: None)
    db._conn().close()
    conn = sqlite3.connect(out)
    conn.execute("PRAGMA journal_mode=DELETE")
    conn.execute("VACUUM")
    conn.close()
    print(f"{out}: {', '.join(titles)} ({out.stat().st_size / 2**20:.0f} MB, {time.time() - t:.0f} s)")


if __name__ == "__main__":
    main()
