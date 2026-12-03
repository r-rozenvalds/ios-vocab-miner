"""Split subtitle lines into words with the same scanner the hover lookup uses."""
from __future__ import annotations

import re
from dataclasses import dataclass

from ..dictionary.kana import has_kanji, is_japanese, is_kana
from ..dictionary.translator import Translator


@dataclass
class Token:
    start: int  # char offset in line text
    end: int
    text: str
    expression: str = ""  # dictionary form, "" if not a dictionary word
    reading: str = ""
    word_id: tuple[str, int] | None = None  # (dictionary, sequence): shared by every spelling
    pos: frozenset[str] = frozenset()  # part-of-speech tags of all senses (n, v5, int, prt…)
    rank: int | None = None  # frequency rank, if a frequency dictionary knows the word


# Very common grammatical words that would otherwise light up every line.
SKIP_WORDS = {
    "の", "は", "が", "を", "に", "で", "と", "も", "へ", "や", "か", "よ", "ね", "な", "わ", "ぞ", "ぜ", "さ",
    "て", "た", "だ", "です", "ます", "する", "いる", "ある", "なる", "これ", "それ", "あれ", "この", "その",
    "あの", "から", "まで", "より", "けど", "でも", "って", "という", "こと", "もの", "ない",
}


def tokenize(translator: Translator, text: str) -> list[Token]:
    tokens: list[Token] = []
    i = 0
    while i < len(text):
        if not is_japanese(text[i]):
            j = i + 1
            while j < len(text) and not is_japanese(text[j]):
                j += 1
            tokens.append(Token(i, j, text[i:j]))
            i = j
            continue
        res = _pick(translator.find_terms(text[i:]), text, i)
        if res is None:
            # Unknown katakana runs (names like ギルベルト) become one token instead of single characters.
            j = _katakana_run_end(text, i) if _is_katakana(text[i]) else i + 1
            tokens.append(Token(i, j, text[i:j]))
            i = j
            continue
        e = res.entry
        tokens.append(Token(i, i + res.length, res.source, e.expression, e.reading, e.word_id, _pos(e),
                            e.frequency_rank()))
        i += res.length
    return tokens


def _is_katakana(c: str) -> bool:
    return "ァ" <= c <= "ヺ" or c == "ー"


def _katakana_run_end(text: str, i: int) -> int:
    j = i
    while j < len(text) and _is_katakana(text[j]):
        j += 1
    return max(j, i + 1)


_POS_RE = re.compile(r"^(n|n-.*|v.*|adj.*|adv.*|pn|prt|conj|int|aux.*|cop.*|exp|pref|suf|ctr|num|unc)$")
_RARE_TAGS = {"arch", "obs", "obsc", "rare", "dated"}


def _tags(entry) -> frozenset[str]:
    return frozenset(tag for tags, _ in entry.senses for tag in tags.split())


def _pos(entry) -> frozenset[str]:
    """Part-of-speech tags only (drops usage notes like uk, col, arch and field tags)."""
    return frozenset(t for t in _tags(entry) if _POS_RE.match(t))


def _plausible(r, i: int, text: str) -> bool:
    end = i + r.length
    if end < len(text) and _is_katakana(text[end]) and _is_katakana(text[end - 1]):
        return False  # would cut a katakana word in half
    e = r.entry
    if all(is_kana(c) for c in r.source) and has_kanji(e.expression):
        tags = _tags(e)
        rank = e.frequency_rank()
        # Plain kana matching a rare kanji word by its reading (うか → 羽化, では → 出端).
        if "uk" not in tags and (rank is None or rank > 10000):
            return False
    return True


def _pick(results, text: str, i: int):
    """Choose the segmentation at position i from the lookup results (best first).

    - Never end a match inside a katakana word (ギル|ベルト → ぎる, おケ|ガ → 桶).
    - Prefer a real word over a set phrase (と言った → と + 言う), so the phrase's words get counted.
    """
    ok = [r for r in results if _plausible(r, i, text)]
    if not ok:
        return None
    # Archaic/obsolete readings only if nothing else fits (すか, ちゃん → 父).
    ok.sort(key=lambda r: bool(_tags(r.entry) & _RARE_TAGS))  # stable: keeps best-first order otherwise
    for r in ok:
        if "exp" not in _pos(r.entry):
            return r
    return ok[0]


# Parts of speech that are grammar rather than vocabulary.
GRAMMAR_POS = {"int", "prt", "conj", "aux", "aux-v", "aux-adj", "cop", "cop-da", "pn"}
COMMON_RANK = 300  # the ~300 most frequent words are assumed known (mostly grammar and greetings)


def is_vocabulary(t: Token) -> bool:
    """Whether a token counts as a vocabulary word (for highlighting, coverage and i+1)."""
    if not t.expression or t.expression in SKIP_WORDS:
        return False
    kana_only = all(is_kana(c) for c in t.text)
    if kana_only and not t.pos:
        return False  # kana fragments with no part of speech (があ…)
    if kana_only and (len(t.text) == 1 or t.pos & GRAMMAR_POS):
        return False  # あ, うん, かしら…
    if t.pos and t.pos <= GRAMMAR_POS:
        return False  # purely grammatical even when written in kanji (又, 及び…)
    if kana_only and t.pos and t.pos <= GRAMMAR_POS | {"exp"}:
        return False  # kana set phrases picked up by longest-match (これは, ここに…)
    if t.rank is not None and t.rank <= COMMON_RANK:
        return False
    return True


def is_song_line(text: str) -> bool:
    """Song lyrics (♪…) shouldn't count towards coverage / i+1."""
    return "♪" in text or "♫" in text or "〜♪" in text
