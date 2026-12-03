"""Load subtitles from external files or from text tracks embedded in a video."""
from __future__ import annotations

import hashlib
import html
import json
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

import pysubs2

from ..paths import cache_dir, find_executable
from .model import SubLine, SubTrack

SUB_EXTS = {".srt", ".ass", ".ssa", ".vtt"}
TEXT_CODECS = {"ass", "ssa", "subrip", "srt", "webvtt", "mov_text", "text"}
_NO_WINDOW = 0x08000000 if sys.platform == "win32" else 0  # CREATE_NO_WINDOW

_SPEAKER_RE = re.compile(r"^\s*[（(][^（）()\n]{1,15}[）)]\s*")
_JA_RE = re.compile(r"[぀-ヿ一-鿿]")


@dataclass
class EmbeddedTrack:
    stream_index: int  # absolute ffmpeg stream index
    sub_index: int  # index among subtitle streams (0:s:N)
    codec: str
    language: str
    title: str

    @property
    def is_text(self) -> bool:
        return self.codec in TEXT_CODECS

    def label(self) -> str:
        parts = [f"#{self.sub_index + 1}", self.language or "und", self.title, f"[{self.codec}]"]
        return " ".join(p for p in parts if p)


@dataclass
class ExternalCandidate:
    path: Path
    language: str
    score: int


# ---------------------------------------------------------------- parsing
_BIDI_RE = re.compile("[​-‏‪-‮⁦-⁩﻿]")
_HTML_TAG_RE = re.compile(r"</?[a-zA-Z][^>]*>")


def clean_text(text: str, strip_speakers: bool = True) -> str:
    text = _BIDI_RE.sub("", html.unescape(text))
    text = _HTML_TAG_RE.sub("", text)  # stray <i>, <font> tags in SRT
    text = re.sub(r"\{\\[^}]*\}", "", text)  # ASS override tags
    lines = []
    for ln in text.replace("\\N", "\n").replace("\\n", "\n").split("\n"):
        ln = ln.replace("\\h", " ").strip()
        if strip_speakers:
            ln = _SPEAKER_RE.sub("", ln).strip()
        if ln:
            lines.append(ln)
    return "\n".join(lines)


def parse_subs(subs: pysubs2.SSAFile, strip_speakers: bool = True) -> list[SubLine]:
    lines: list[SubLine] = []
    for ev in subs.events:
        if ev.is_comment or ev.is_drawing or "\\p1" in ev.text:
            continue
        text = clean_text(ev.plaintext, strip_speakers)
        if not text:
            continue
        # Merge events that share exact timing (ASS often splits one line into several events).
        if lines and lines[-1].start == ev.start and lines[-1].end == ev.end:
            if text not in lines[-1].text:
                lines[-1].text += "\n" + text
            continue
        lines.append(SubLine(len(lines), ev.start, ev.end, text))
    return lines


def guess_language(path: Path, lines: list[SubLine] | None = None) -> str:
    name = path.name.lower()
    if re.search(r"[._\-\[ ](ja|jp|jpn|japanese)[._\-\] ]", name):
        return "ja"
    if re.search(r"[._\-\[ ](en|eng|english)[._\-\] ]", name):
        return "en"
    if lines:
        sample = "".join(l.text for l in lines[:50])
        if sample and len(_JA_RE.findall(sample)) / len(sample) > 0.2:
            return "ja"
        return "en"
    return ""


def load_file(path: Path, strip_speakers: bool = True, language: str = "") -> SubTrack:
    subs = pysubs2.load(str(path), encoding=_detect_encoding(path))
    lines = parse_subs(subs, strip_speakers)
    return SubTrack(lines, language or guess_language(path, lines), path.name, str(path))


def _detect_encoding(path: Path) -> str:
    raw = path.read_bytes()[:4096]
    if raw.startswith(b"\xef\xbb\xbf"):
        return "utf-8-sig"
    if raw.startswith((b"\xff\xfe", b"\xfe\xff")):
        return "utf-16"
    try:
        path.read_bytes().decode("utf-8")
        return "utf-8"
    except UnicodeDecodeError:
        return "cp932"


# ---------------------------------------------------------------- embedded
def _run(args: list[str], timeout: int = 120) -> subprocess.CompletedProcess:
    return subprocess.run(args, capture_output=True, timeout=timeout, creationflags=_NO_WINDOW)


def probe_streams(video: Path) -> dict:
    ffprobe = find_executable("ffprobe")
    if not ffprobe:
        raise RuntimeError("ffprobe not found")
    r = _run([ffprobe, "-v", "error", "-show_streams", "-of", "json", str(video)], timeout=60)
    return json.loads(r.stdout or b"{}")


def embedded_subtitle_tracks(video: Path) -> list[EmbeddedTrack]:
    out = []
    n = 0
    for s in probe_streams(video).get("streams", []):
        if s.get("codec_type") != "subtitle":
            continue
        tags = s.get("tags", {})
        out.append(
            EmbeddedTrack(
                s["index"],
                n,
                s.get("codec_name", "?"),
                _norm_lang(tags.get("language", "")),
                tags.get("title", ""),
            )
        )
        n += 1
    return out


def _norm_lang(code: str) -> str:
    code = (code or "").lower()
    return {"jpn": "ja", "jp": "ja", "ja": "ja", "eng": "en", "en": "en"}.get(code, code)


def extract_embedded(video: Path, track: EmbeddedTrack, strip_speakers: bool = True) -> SubTrack:
    if not track.is_text:
        raise ValueError(f"Track {track.label()} is image-based and can't be used for lookups")
    st = video.stat()
    key = hashlib.sha1(f"{video}|{st.st_size}|{st.st_mtime_ns}|{track.stream_index}".encode()).hexdigest()[:16]
    ext = ".ass" if track.codec in ("ass", "ssa") else ".srt"
    out = cache_dir() / "subs" / f"{key}{ext}"
    if not out.exists():
        out.parent.mkdir(parents=True, exist_ok=True)
        ffmpeg = find_executable("ffmpeg")
        if not ffmpeg:
            raise RuntimeError("ffmpeg not found")
        tmp = out.with_suffix(".tmp" + ext)
        r = _run([ffmpeg, "-y", "-v", "error", "-i", str(video), "-map", f"0:{track.stream_index}", "-c:s",
                  "ass" if ext == ".ass" else "srt", str(tmp)], timeout=300)
        if r.returncode != 0:
            raise RuntimeError(f"ffmpeg failed extracting subtitles: {r.stderr.decode(errors='replace')[-400:]}")
        tmp.replace(out)
    subs = pysubs2.load(str(out), encoding="utf-8")
    lines = parse_subs(subs, strip_speakers)
    lang = track.language or guess_language(out, lines)
    return SubTrack(lines, lang, track.label(), f"embedded:{track.stream_index}")


# ---------------------------------------------------------------- discovery
_EP_PATTERNS = [
    re.compile(r"S\d{1,2}E(\d{1,4})", re.I),
    re.compile(r"第(\d{1,4})[話回]"),
    re.compile(r"\bEP?\.?\s?(\d{1,4})\b", re.I),
    re.compile(r"\s-\s(\d{1,4})(?:v\d)?\b"),
    re.compile(r"(?<![\dx])(\d{2,3})(?![\dpx])"),
]


def episode_number(name: str) -> int | None:
    stem = re.sub(r"\[[0-9A-Fa-f]{8}\]", "", name)  # CRC tags
    stem = re.sub(r"\b(1080|720|480|2160)p\b|\bx26[45]\b|\b10.?bits?\b", "", stem, flags=re.I)
    for p in _EP_PATTERNS:
        m = p.search(stem)
        if m:
            return int(m.group(1))
    return None


def _clean_show_name(name: str) -> str:
    t = re.sub(r"\[[^\]]*\]|\([^)]*\)", " ", name)
    t = re.sub(r"(?i)\b(S\d+E\d+|S\d+\b|Season\s*\d+|EP?\s?\d+|第\d+[話回]).*$", "", t)
    t = re.sub(r"\s-\s\d{1,4}\b.*$", "", t)
    t = re.sub(r"^\d+\.\s*", "", t)
    t = re.sub(r"[._]+", " ", t)
    return re.sub(r"\s+", " ", t).strip(" -+")


def guess_show_name(video: Path, subtitle: Path | None = None) -> str:
    """Best-effort series title from the file / subtitle / folder names."""
    candidates = [video.stem]
    if subtitle:
        candidates.append(subtitle.stem)
    candidates += [video.parent.name, video.parent.parent.name]
    for c in candidates:
        name = _clean_show_name(c)
        if len(name) >= 3 and re.search(r"[A-Za-z぀-鿿]", name):
            return name
    return video.stem


def find_external(video: Path) -> list[ExternalCandidate]:
    """Subtitle files next to the video or in its parent folder, best match first."""
    ep = episode_number(video.name)
    dirs = [video.parent, video.parent.parent]
    cands: list[ExternalCandidate] = []
    seen = set()
    for d in dirs:
        try:
            files = list(d.iterdir())
        except OSError:
            continue
        for f in files:
            if f.suffix.lower() not in SUB_EXTS or f in seen:
                continue
            seen.add(f)
            score = 0
            if f.stem.lower().startswith(video.stem.lower()):
                score = 100
            else:
                fe = episode_number(f.name)
                if ep is not None and fe == ep:
                    score = 60 if d == video.parent else 50
            if score:
                cands.append(ExternalCandidate(f, guess_language(f), score))
    cands.sort(key=lambda c: -c.score)
    return cands


# ---------------------------------------------------------------- chapters
@dataclass
class Chapter:
    start: int  # ms
    end: int
    title: str

    @property
    def kind(self) -> str:
        """'op', 'ed', 'intro' (may contain dialogue), or '' for normal chapters."""
        t = self.title.strip().lower()
        if re.match(r"^(op|opening|オープニング)\b", t) or t in ("op", "opening"):
            return "op"
        if re.match(r"^(ed|ending|outro|credits|エンディング|preview|next episode|予告)\b", t):
            return "ed"
        if re.match(r"^(intro|prologue|avant)\b", t):
            return "intro"
        return ""


def chapters(video: Path) -> list[Chapter]:
    ffprobe = find_executable("ffprobe")
    if not ffprobe:
        return []
    r = _run([ffprobe, "-v", "error", "-show_chapters", "-of", "json", str(video)], timeout=60)
    out = []
    for c in json.loads(r.stdout or b"{}").get("chapters", []):
        out.append(Chapter(int(float(c["start_time"]) * 1000), int(float(c["end_time"]) * 1000),
                           c.get("tags", {}).get("title", "")))
    return out


def song_region(ch: Chapter, line_spans: list[tuple[int, int]]) -> tuple[int, int] | None:
    """The skippable part of an OP/ED/intro chapter.

    OP/ED chapters are skipped whole. An "Intro" chapter often holds a cold open followed by the
    opening song, so only the stretch after its last subtitle line is skipped (if ≥ 30 s).
    """
    if ch.kind in ("op", "ed"):
        return ch.start, ch.end
    if ch.kind == "intro":
        inside = [e for s, e in line_spans if ch.start <= s < ch.end]
        start = (max(inside) + 1000) if inside else ch.start
        if ch.end - start >= 30_000:
            return start, ch.end
    return None
