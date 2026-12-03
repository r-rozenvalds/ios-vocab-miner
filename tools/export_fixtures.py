"""Write the expected results of the desktop (Python) implementation as JSON, for the Dart port's tests.

    python tools/export_fixtures.py                      # mini dictionary -> test/fixtures/
    python tools/export_fixtures.py --db dictionary.db --out test/fixtures_full   # the real dictionary

The reference code is a copy of desktop Kagayaku's app/ package in tools/reference (needs `pip install pysubs2`).
"""
from __future__ import annotations

import argparse
import json
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools" / "reference"))

from app.anki import template  # noqa: E402
from app.dictionary import kana  # noqa: E402
from app.dictionary.db import DictionaryDB  # noqa: E402
from app.dictionary.deinflect import default_deinflector  # noqa: E402
from app.dictionary.importer import import_zip  # noqa: E402
from app.dictionary.translator import Translator, frequency_stars  # noqa: E402
from app.known import KnownWords, build_word_ids  # noqa: E402
from app.subtitles import loader  # noqa: E402
from app.subtitles.model import SubLine, SubTrack  # noqa: E402
from app.subtitles.sync import estimate_offset  # noqa: E402
from app.subtitles.tokenizer import is_song_line, is_vocabulary, tokenize  # noqa: E402

# Desktop tests/conftest.py TERMS + extras from tests/test_features.py, plus a few tokenizer edge cases.
TERMS = [
    ["食べる", "たべる", "v1 vt", "v1", 100, ["to eat"], 1, "⭐ ichi news13k"],
    ["食べる", "たべる", "v1 vt", "v1", 99, ["to live on (e.g. a salary)", "to subsist on"], 1, "⭐ ichi news13k"],
    ["行く", "いく", "v5k-s vi", "v5", 100, ["to go", "to move (towards)"], 2, "⭐ ichi news1k"],
    ["する", "する", "vs-i", "vs", 100, ["to do"], 3, "⭐"],
    ["持参", "じさん", "n vs", "vs", 100, ["bringing", "taking", "carrying"], 4, "news8k"],
    ["お化け", "おばけ", "n", "", 100, ["goblin", "monster"], 5, ""],
    ["瞳", "ひとみ", "n", "", 100, ["pupil (of the eye)"], 6, "news11k"],
    ["少佐", "しょうさ", "n", "", 100, ["major", "lieutenant commander"], 7, "news12k"],
    ["美しい", "うつくしい", "adj-i", "adj-i", 100, ["beautiful", "lovely"], 8, "news3k"],
    ["分かる", "わかる", "v5r vi", "v5", 100, ["to understand"], 9, "news1k"],
    ["の", "の", "prt", "", 100, ["of"], 10, ""],
    ["行う", "おこなう", "v5", "v5", 100, ["to carry out"], 20, "⭐ news1k"],
    ["一つ", "ひとつ", "n", "", 100, ["one"], 30, ""],
    ["ひとつ", "ひとつ", "n", "", 99, ["one"], 30, ""],
    ["帰る", "かえる", "v5", "v5", 100, ["to return"], 40, ""],
    ["蛙", "かえる", "n", "", 100, ["frog"], 41, ""],
    ["タイプライター", "タイプライター", "n", "", 100, ["typewriter"], 50, ""],
    ["タイプ", "タイプ", "n", "", 100, ["type"], 51, ""],
    ["という", "という", "exp", "", 100, ["called; named"], 52, ""],
    ["と", "と", "prt", "", 100, ["and; with"], 53, ""],
    ["言う", "いう", "v5u vt", "v5", 100, ["to say"], 54, "⭐ news1k"],
    ["羽化", "うか", "n vs", "vs", 100, ["emergence (of an insect)"], 55, ""],
    ["父", "ちち", "n", "", 100, ["father"], 56, "news2k"],
    ["父", "ちゃん", "n arch", "", 90, ["father (archaic)"], 56, ""],
    ["ちゃん", "ちゃん", "suf", "", 100, ["suffix for familiar person"], 57, ""],
    ["ください", "ください", "aux-v", "", 100, ["please"], 58, ""],
    ["怖い", "こわい", "adj-i", "adj-i", 100, ["scary"], 59, "news5k"],
    ["本当", "ほんとう", "n adj-na", "", 100, ["truth; reality"], 60, "news2k"],
    ["愛する", "あいする", "vs-s vt", "vs", 100, ["to love"], 61, "news4k"],
    ["早い", "はやい", "adj-i", "adj-i", 100, ["early; fast"], 62, ""],
    ["時間", "じかん", "n", "", 100, ["time"], 63, "news1k"],
    ["長い", "ながい", "adj-i", "adj-i", 100, ["long"], 64, ""],
    ["漢字", "かんじ", "n", "", 100, ["kanji"], 65, ""],
]
META = [
    ["行く", "freq", {"reading": "いく", "frequency": {"value": 44, "displayValue": "44"}}],
    ["行う", "freq", {"reading": "おこなう", "frequency": {"value": 361, "displayValue": "361"}}],
    ["言う", "freq", 120],
    ["時間", "freq", "250㋕"],
    ["本当", "freq", {"value": 900}],
    ["瞳", "pitch", {"reading": "ひとみ", "pitches": [{"position": 0}, {"position": 0}]}],
    ["美しい", "pitch", {"reading": "うつくしい", "pitches": [{"position": 4}]}],
    ["持参", "pitch", {"reading": "じさん", "pitches": [{"position": 0}, {"position": 1}]}],
]

DEINFLECT_WORDS = [
    "食べなかった", "食べさせられなかった", "行って", "行った", "してしまった", "美しくない", "美しかった", "分かんない",
    "食べたい", "食べます", "食べよう", "食べれば", "食べちゃった", "行かせる", "持参した", "来なかった", "読んでいる",
    "見られる", "書かれた", "泳いだ", "死んだ", "飛ばない", "待ちます", "させられる", "静かな", "早く", "高すぎる",
]

LOOKUPS = [
    "食べなかったよ", "瞳がある", "オバケが", "持参したタイプ", "行く", "持参", "お化け", "行って", "瞳", "美しかった",
    "ひとつください", "かえる", "タイプライターになります", "と言った", "うかつ", "ちゃん", "父", "分かんない", "ギルベルト",
]

SENTENCES = [
    "こちらが持参したタイプライターになります", "食べなかったよ", "ひとつください", "お化けがいる", "美しい瞳",
    "ギルベルト少佐と言った", "行ってらっしゃい！", "Hello 本当に怖い", "うかつ", "ちゃんと分かんない", "愛してる",
    "長い時間", "♪～ 愛してる", "タイプライター", "持参します。行こう",
]

NAMES = [
    "Smoking.Behind.the.Supermarket.With.You.S01E12.Smoke.12.1080p.NF.WEB-DL.DUAL.AAC2.0.H.264.MSubs-ToonsHub.mkv",
    "[Judas] Bocchi the Rock! - 01.mkv", "[SubsPlease] Frieren - 28 (1080p) [ABCDEF12].mkv",
    "Violet Evergarden 第05話.ja.srt", "[Group] Show - 07v2 [1080p x265 10bit].mkv", "Show.EP03.mkv", "Show E 4 720p.mkv",
    "Show 2160p x264 112.mkv", "ショー 第１２話.ass", "話01.srt", "01. Pilot.mkv", "Movie (2019).mkv", "Season 2/Show S02E03.ass",
]

CLEAN = [
    "<i>（ギルベルト）こちらが持参した</i>", "&amp;&lt;b&gt; &#x41;&#66;&nbsp;x", "{\\an8}♪～ 愛してる", "(少佐) 分かんない",
    "a\\Nb\\nc\\hd", "​ゼロ﻿幅", "  \n  ", "（長い長い長い長い長い名前の人物です）残る",
]


def build_mini_db(path: Path) -> DictionaryDB:
    tmp = Path(tempfile.mkdtemp())
    with zipfile.ZipFile(tmp / "jm.zip", "w") as z:
        z.writestr("index.json", json.dumps({"title": "JM", "format": 3, "revision": "1"}))
        z.writestr("term_bank_1.json", json.dumps(TERMS, ensure_ascii=False))
    with zipfile.ZipFile(tmp / "meta.zip", "w") as z:
        z.writestr("index.json", json.dumps({"title": "Meta", "format": 3}))
        z.writestr("term_meta_bank_1.json", json.dumps(META, ensure_ascii=False))
    if path.exists():
        path.unlink()
    db = DictionaryDB(path)
    import_zip(db, tmp / "jm.zip")
    import_zip(db, tmp / "meta.zip")
    db._conn().execute("PRAGMA journal_mode=DELETE")  # single file, no -wal sidecar
    db._conn().commit()
    return db


def entry_json(e) -> dict:
    return {
        "expression": e.expression, "reading": e.reading, "dictionary": e.dictionary, "rules": e.rules,
        "term_tags": e.term_tags, "score": e.score, "sequence": e.sequence,
        "senses": [[t, g] for t, g in e.senses],
        "frequencies": [[f.dictionary, f.value, f.display] for f in e.frequencies],
        "pitches": e.pitches, "stars": frequency_stars(e), "rank": e.frequency_rank(),
    }


def token_json(t) -> dict:
    return {
        "start": t.start, "end": t.end, "text": t.text, "expression": t.expression, "reading": t.reading,
        "word_id": list(t.word_id) if t.word_id else None, "pos": sorted(t.pos), "rank": t.rank,
        "vocab": is_vocabulary(t),
    }


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", type=Path, help="existing dictionary.db (default: build the mini dictionary)")
    ap.add_argument("--out", type=Path, default=ROOT / "test" / "fixtures")
    ap.add_argument("--sentences", type=Path, help="extra sentences, one per line (real-dictionary run)")
    args = ap.parse_args()
    out: Path = args.out
    out.mkdir(parents=True, exist_ok=True)

    if args.db:
        db = DictionaryDB(args.db)
        db_name = None
    else:
        db = build_mini_db(out / "mini.db")
        db_name = "mini.db"
    tr = Translator(db)
    de = default_deinflector()
    sentences = list(SENTENCES)
    if args.sentences:
        sentences += [s.strip() for s in args.sentences.read_text(encoding="utf-8").splitlines() if s.strip()]

    fx: dict = {"db": db_name}
    fx["deinflect"] = [
        {"input": w, "results": [[d.text, d.conditions, d.trace] for d in de.deinflect(w)]} for w in DEINFLECT_WORDS
    ]
    fx["lookup"] = [
        {"input": s, "results": [
            {"source": r.source, "deinflected": r.deinflected, "trace": r.trace, "entry": entry_json(r.entry)}
            for r in tr.find_terms(s)
        ]}
        for s in LOOKUPS + sentences
    ]
    fx["tokenize"] = [{"text": s, "song": is_song_line(s), "tokens": [token_json(t) for t in tokenize(tr, s)]}
                      for s in sentences]

    # Known words: spelling spread + statuses + coverage over the sentences.
    known = KnownWords({"一つ": "mature", "瞳": "new", "持参": "learning", "かえる": "mature", "美しい": "learning"})
    known.by_id = build_word_ids(db, known.by_term)
    known.mined.add("少佐")
    fx["known"] = {
        "by_term": known.by_term, "mined": sorted(known.mined),
        "by_id": [[k[0], k[1], v] for k, v in sorted(known.by_id.items())],
        "word_ids": {t: sorted(list(x) for x in ids) for t, ids in db.word_ids(list(known.by_term)).items()},
        "statuses": [{"text": s, "status": [known.token_status(t) for t in tokenize(tr, s)]} for s in sentences],
    }
    track = SubTrack([SubLine(i, i * 2000, i * 2000 + 1500, s) for i, s in enumerate(sentences)])
    toks = {i: tokenize(tr, l.text) for i, l in enumerate(track.lines)}
    counts, unknown_all, words, kn, i1 = {}, set(), 0, 0, 0
    for idx, ts in toks.items():
        unknown = set()
        song = is_song_line(track.lines[idx].text)
        for t in ts:
            if not is_vocabulary(t):
                continue
            st = known.token_status(t)
            if not song:
                words += 1
                kn += st is not None
            if st is None:
                unknown.add(t.word_id or t.expression)
        counts[idx] = -1 if song else len(unknown)
        if not song:
            unknown_all |= unknown
            i1 += len(unknown) == 1
    fx["coverage"] = {"sentences": sentences, "counts": [counts[i] for i in range(len(sentences))],
                      "words": words, "known": kn, "unknown_unique": len(unknown_all), "i1_lines": i1}

    # Card fields (desktop media mode) for a few lookups.
    cards = []
    for s, start, ln in [("こちらが\n持参したタイプライターになります", 5, 2), ("美しい瞳", 3, 1), ("行ってらっしゃい", 0, 2)]:
        r = tr.find_terms(s[start:])[0]
        card = template.CardData(entry=r.entry, sentence=s, word_start=start, word_len=ln, translation="A <test>\nline",
                                 screenshot_file="a.jpg", word_audio_file="w.wav", sentence_audio_file="",
                                 source="Show & Co", timestamp_ms=3_725_000)
        mapping = dict(template_fields())
        mapping["All"] = "{furigana}|{glossary-first}|{stars}|{sentence-plain}|{source}|{timestamp}|{pitch}|{frequency}|{reading}|{unknown}"
        cards.append({"input": s[start:], "sentence": s, "start": start, "len": ln, "fields": template.render_fields(mapping, card)})
    fx["template"] = cards
    fx["timestamps"] = [[ms, template.format_timestamp(ms)] for ms in (-114000, 0, 59_999, 61_000, 3_599_000, 3_600_000, 36_061_000)]

    if not args.db:
        fx["kana"] = {
            "kata_to_hira": [[s, kana.kata_to_hira(s)] for s in ("オバケ", "ヴァイオレット", "ヶ月ー", "abcカ")],
            "hira_to_kata": [[s, kana.hira_to_kata(s)] for s in ("おばけ", "ゔぁ", "ゖ")],
            "furigana": [[e, r, kana.furigana_anki(e, r)] for e, r in (
                ("食べる", "たべる"), ("持参", "じさん"), ("お化け", "おばけ"), ("取り扱い", "とりあつかい"), ("日本", "にほん"),
                ("食べる", ""), ("ひとつ", "ひとつ"), ("一つ", "ひとつ"), ("可愛い", "かわいい"), ("取り扱い", "xyz"))],
            "morae": [[s, kana.morae(s)] for s in ("きょう", "シャッター", "ちゃん", "")],
            "pitch_html": [[r, p, kana.pitch_html(r, p)] for r, p in (("やね", 1), ("ひとみ", 0), ("うつくしい", 4), ("<&>", 2))],
        }
        fx["names"] = [{"name": n, "episode": loader.episode_number(n), "clean": loader._clean_show_name(n),
                        "language": loader.guess_language(Path(n))} for n in NAMES]
        fx["clean_text"] = [[s, loader.clean_text(s), loader.clean_text(s, strip_speakers=False)] for s in CLEAN]
        subs = []
        for f in sorted((ROOT / "test" / "fixtures" / "subs").iterdir()):
            t = loader.load_file(f)
            subs.append({"file": f.name, "language": t.language,
                         "lines": [[l.index, l.start, l.end, l.text] for l in t.lines]})
        fx["subs"] = subs
        a = SubTrack([SubLine(i, s, s + 1200, "") for i, s in enumerate(range(5_000, 600_000, 3_700))])
        b = SubTrack([SubLine(i, s + 2_350, s + 3_550, "") for i, s in enumerate(range(5_000, 600_000, 3_700))][3:-5])
        b2 = SubTrack([SubLine(i, s - 41_120, s - 40_000, "") for i, s in enumerate(range(80_000, 400_000, 2_900))], delay=500)
        fx["sync"] = [
            {"track": [l.start for l in b.lines], "ref": [l.start for l in a.lines], "ref_delay": 0, "result": list(estimate_offset(b, a))},
            {"track": [l.start for l in a.lines], "ref": [l.start for l in b2.lines], "ref_delay": 500, "result": list(estimate_offset(a, b2))},
        ]
        ch = loader.Chapter
        fx["chapters"] = {
            "kinds": [[t, ch(0, 1, t).kind] for t in ("Opening", "OP", "op 2", "ED", "Ending", "Preview", "予告", "Intro",
                                                     "Avant", "Part A", "オープニング", "Opening Credits", "credits")],
            "regions": [
                [0, 90_000, "Opening", [], loader.song_region(ch(0, 90_000, "Opening"), [])],
                [0, 155_000, "Intro", [[19_000, 21_000], [92_000, 95_000]],
                 loader.song_region(ch(0, 155_000, "Intro"), [(19_000, 21_000), (92_000, 95_000)])],
                [0, 100_000, "Intro", [[19_000, 80_000]], loader.song_region(ch(0, 100_000, "Intro"), [(19_000, 80_000)])],
                [155_000, 700_000, "Part A", [], loader.song_region(ch(155_000, 700_000, "Part A"), [])],
            ],
        }
        vid = "Show/Season 1/[Group] Show - 05 [1080p].mkv"
        paths = ["Show/Season 1/[Group] Show - 05 [1080p].ja.srt", "Show/Season 1/[Group] Show - 05 [1080p].en.ass",
                 "Show/Season 1/Show 05.jpn.srt", "Show/Subs/Show - 05.ass", "Show/Season 1/Show 06.srt",
                 "Show/Season 1/[Group] Show - 05 [1080p].mkv", "Show/notes.txt"]
        fx["match"] = {"video": vid, "paths": paths, "result": _match(vid, paths)}

    (out / "expected.json").write_text(json.dumps(fx, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"wrote {out / 'expected.json'}")


def template_fields():
    return {
        "Front target word": "{expression}", "Front sentence": "{sentence}", "Back translation": "{sentence-translation}",
        "Back explanation": "{explanation}", "Back-Image": "{screenshot}", "Back-audio": "{word-audio}",
        "Back-audio-example": "{sentence-audio}",
    }


def _match(video: str, paths: list[str]) -> list:
    """Desktop find_external's scoring applied to a list of paths (what lib/core/subtitles/episodes.dart does)."""
    vp = Path(video)
    ep = loader.episode_number(vp.name)
    out = []
    for p in map(Path, paths):
        if p.suffix.lower() not in loader.SUB_EXTS:
            continue
        score = 0
        if p.stem.lower().startswith(vp.stem.lower()):
            score = 100
        elif ep is not None and loader.episode_number(p.name) == ep:
            score = 60 if p.parent == vp.parent else 50
        if score:
            out.append([p.as_posix(), loader.guess_language(p), score])
    out.sort(key=lambda c: -c[2])
    return out


if __name__ == "__main__":
    main()
