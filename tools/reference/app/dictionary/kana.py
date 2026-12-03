"""Kana helpers."""
from __future__ import annotations

_KATA_START, _KATA_END = 0x30A1, 0x30F6
_OFFSET = 0x60


def kata_to_hira(text: str) -> str:
    return "".join(chr(ord(c) - _OFFSET) if _KATA_START <= ord(c) <= _KATA_END else c for c in text)


def hira_to_kata(text: str) -> str:
    return "".join(
        chr(ord(c) + _OFFSET) if _KATA_START - _OFFSET <= ord(c) <= _KATA_END - _OFFSET else c for c in text
    )


def is_kana(c: str) -> bool:
    o = ord(c)
    return 0x3041 <= o <= 0x309F or 0x30A0 <= o <= 0x30FF or c == "ー"


def is_kanji(c: str) -> bool:
    o = ord(c)
    return 0x4E00 <= o <= 0x9FFF or 0x3400 <= o <= 0x4DBF or c in "々〆ヶ"


def is_japanese(c: str) -> bool:
    return is_kana(c) or is_kanji(c) or c in "〇ヵヶ"


def has_kanji(text: str) -> bool:
    return any(is_kanji(c) for c in text)


def furigana_segments(expression: str, reading: str) -> list[tuple[str, str]]:
    """Split expression into (text, reading-or-empty) segments by aligning kana.

    食べる/たべる -> [("食", "た"), ("べる", "")]. Falls back to a single segment.
    """
    if not reading or not has_kanji(expression) or expression == reading:
        return [(expression, "")]
    # Build groups of kanji / kana runs.
    groups: list[tuple[str, bool]] = []
    for c in expression:
        k = not is_kana(c)
        if groups and groups[-1][1] == k:
            groups[-1] = (groups[-1][0] + c, k)
        else:
            groups.append((c, k))
    hira_reading = kata_to_hira(reading)

    def solve(gi: int, pos: int) -> list[tuple[str, str]] | None:
        if gi == len(groups):
            return [] if pos == len(hira_reading) else None
        text, is_k = groups[gi]
        if not is_k:
            t = kata_to_hira(text)
            if hira_reading.startswith(t, pos):
                rest = solve(gi + 1, pos + len(t))
                return None if rest is None else [(text, ""), *rest]
            return None
        # kanji run: try every possible length (shortest first is wrong for 2+ kanji; try all)
        for end in range(pos + 1, len(hira_reading) + 1):
            rest = solve(gi + 1, end)
            if rest is not None:
                return [(text, reading[pos:end]), *rest]
        return None

    return solve(0, 0) or [(expression, reading)]


def furigana_anki(expression: str, reading: str) -> str:
    """Anki-style furigana: 食[た]べる."""
    out = []
    for text, r in furigana_segments(expression, reading):
        out.append(f" {text}[{r}]" if r else text)
    return "".join(out).strip()


_SMALL = set("ゃゅょぁぃぅぇぉゎャュョァィゥェォヮ")


def morae(reading: str) -> list[str]:
    """Split kana into morae (きょう -> [きょ, う])."""
    out: list[str] = []
    for c in reading:
        if c in _SMALL and out:
            out[-1] += c
        else:
            out.append(c)
    return out


def pitch_pattern(n_morae: int, position: int) -> list[bool]:
    """High/low for each mora plus the following particle (len n+1). 0 = heiban."""
    if position == 0:
        return [False] + [True] * n_morae
    if position == 1:
        return [True] + [False] * n_morae
    return [False] + [i < position for i in range(1, n_morae + 1)]


def pitch_html(reading: str, position: int) -> str:
    """Reading with an overline on high morae and ꜜ after the drop, e.g. や̄ꜜね [1]."""
    import html as _html

    ms = morae(reading)
    pat = pitch_pattern(len(ms), position)
    parts = []
    for i, m in enumerate(ms):
        txt = _html.escape(m)
        if pat[i]:
            txt = f"<span style='color:#ffb36b; text-decoration: overline'>{txt}</span>"
        parts.append(txt)
        if pat[i] and not pat[i + 1]:
            parts.append("<span style='color:#ff8c69'>ꜜ</span>")
    return "".join(parts) + f" <span style='color:#8a8a8a'>[{position}]</span>"
