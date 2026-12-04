"""Publish the desktop app's known words to a secret GitHub Gist, for the phone's unknown-word colouring.

Reads the known_words table that desktop Kagayaku fills from Anki (refreshed whenever the desktop app runs with
Anki open), writes known_words.json and uploads it to a secret Gist. Prints the raw URL to paste into the phone
(library menu -> Known words). The URL is all the phone needs; secret Gists are unlisted but readable by URL.

Setup (once): create a GitHub token that can only create gists (github.com -> Settings -> Developer settings ->
Personal access tokens -> Fine-grained, "Gists: Read and write"), then either set GITHUB_TOKEN or run
    python tools/publish_known.py --token <token>
which stores it in %APPDATA%/Kagayaku/gist.json (outside the repo) with the Gist id.

    python tools/publish_known.py            # publish (creates the Gist the first time)
    python tools/publish_known.py --dry-run  # only write known_words.json next to app.db
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import sqlite3
import sys
import urllib.request
from pathlib import Path

ORDER = {"mature": 3, "learning": 2, "new": 1}
FILE_NAME = "known_words.json"


def data_dir() -> Path:
    base = os.environ.get("KAGAYAKU_HOME")
    if base:
        return Path(base)
    if sys.platform == "win32":
        return Path(os.environ.get("APPDATA", Path.home())) / "Kagayaku"
    return Path.home() / ".local" / "share" / "kagayaku"


def known_words(db: Path) -> dict[str, str]:
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    try:
        out: dict[str, str] = {}
        for term, status in con.execute("SELECT term, status FROM known_words"):
            if term and ORDER.get(status, 0) > ORDER.get(out.get(term, ""), 0):
                out[term] = status
        return out
    finally:
        con.close()


def github(method: str, url: str, token: str, body: dict | None = None) -> dict:
    req = urllib.request.Request(
        url,
        method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "User-Agent": "kagayaku-publish-known",
            "Content-Type": "application/json",
        },
    )
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.loads(r.read().decode())


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--token", help="GitHub token with gist access (saved for next time)")
    ap.add_argument("--dry-run", action="store_true", help="write known_words.json locally, don't upload")
    args = ap.parse_args()

    home = data_dir()
    db = home / "app.db"
    if not db.exists():
        print(f"No desktop database at {db}. Run desktop Kagayaku with Anki open first.", file=sys.stderr)
        return 1
    words = known_words(db)
    if not words:
        print("The desktop app has no known words yet (open it with Anki running).", file=sys.stderr)
        return 1
    content = json.dumps(
        {"version": 1, "updated": dt.datetime.now().isoformat(timespec="seconds"), "words": words},
        ensure_ascii=False,
        separators=(",", ":"),
    )
    counts = {s: sum(1 for v in words.values() if v == s) for s in ORDER}
    print(f"{len(words)} words ({', '.join(f'{n} {s}' for s, n in counts.items())}), {len(content.encode()) // 1024} KB")

    if args.dry_run:
        out = home / FILE_NAME
        out.write_text(content, encoding="utf-8")
        print(f"Wrote {out}")
        return 0

    cfg_file = home / "gist.json"
    cfg = json.loads(cfg_file.read_text(encoding="utf-8")) if cfg_file.exists() else {}
    if args.token:
        cfg["token"] = args.token.strip()
    token = cfg.get("token") or os.environ.get("GITHUB_TOKEN", "")
    if not token:
        print("No GitHub token: pass --token once or set GITHUB_TOKEN (see the top of this file).", file=sys.stderr)
        return 1

    files = {FILE_NAME: {"content": content}}
    if cfg.get("id"):
        g = github("PATCH", f"https://api.github.com/gists/{cfg['id']}", token, {"files": files})
    else:
        g = github("POST", "https://api.github.com/gists", token,
                   {"public": False, "description": "Kagayaku known words", "files": files})
        cfg["id"] = g["id"]
    cfg_file.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
    owner = g.get("owner", {}).get("login", "")
    print("Published. Paste this URL into the phone (library menu -> Known words):")
    print(f"https://gist.githubusercontent.com/{owner}/{g['id']}/raw/{FILE_NAME}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
