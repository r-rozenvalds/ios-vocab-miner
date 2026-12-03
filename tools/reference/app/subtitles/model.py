"""Subtitle data model."""
from __future__ import annotations

import bisect
from dataclasses import dataclass, field


@dataclass
class SubLine:
    index: int
    start: int  # ms (track time, before delay)
    end: int
    text: str  # plain text, "\n" for line breaks


@dataclass
class SubTrack:
    lines: list[SubLine]
    language: str = ""  # "ja", "en", ""
    title: str = ""
    source: str = ""  # file path or "embedded:<n>"
    delay: int = 0  # ms; positive = subtitles shown later
    _starts: list[int] = field(default_factory=list, repr=False)

    def __post_init__(self) -> None:
        self.lines.sort(key=lambda l: (l.start, l.end))
        for i, l in enumerate(self.lines):
            l.index = i
        self._starts = [l.start for l in self.lines]

    def line_at(self, video_ms: int) -> SubLine | None:
        t = video_ms - self.delay
        i = bisect.bisect_right(self._starts, t) - 1
        # Several lines may overlap; take the latest-starting one that is still active.
        while i >= 0:
            l = self.lines[i]
            if l.start <= t < l.end:
                return l
            if t - l.start > 30_000:
                break
            i -= 1
        return None

    def nearest_index(self, video_ms: int) -> int:
        t = video_ms - self.delay
        i = bisect.bisect_right(self._starts, t) - 1
        return max(0, i)

    def overlapping(self, start_ms: int, end_ms: int, min_ratio: float = 0.3) -> list[SubLine]:
        """Lines overlapping [start, end] in video time by at least min_ratio of the shorter span."""
        out = []
        a0, a1 = start_ms - self.delay, end_ms - self.delay
        i = bisect.bisect_left(self._starts, a0 - 30_000)
        while i < len(self.lines) and self.lines[i].start < a1:
            l = self.lines[i]
            ov = min(a1, l.end) - max(a0, l.start)
            shorter = max(1, min(a1 - a0, l.end - l.start))
            if ov > 0 and ov / shorter >= min_ratio:
                out.append(l)
            i += 1
        return out

    def video_start(self, line: SubLine) -> int:
        return line.start + self.delay

    def video_end(self, line: SubLine) -> int:
        return line.end + self.delay
