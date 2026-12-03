"""Estimate the timing offset between two subtitle tracks (e.g. a Netflix JP .srt vs. BD-timed EN track)."""
from __future__ import annotations

import bisect

from .model import SubTrack


def _score(starts: list[int], ref: list[int], offset: int, tol: int) -> int:
    hits = 0
    for s in starts:
        t = s + offset
        i = bisect.bisect_left(ref, t - tol)
        if i < len(ref) and ref[i] <= t + tol:
            hits += 1
    return hits


def estimate_offset(track: SubTrack, reference: SubTrack, search_ms: int = 60_000) -> tuple[int, float]:
    """Return (delay to apply to `track` so it lines up with `reference`, match ratio 0..1).

    The reference's own delay is taken into account.
    """
    starts = [l.start for l in track.lines]
    ref = sorted(l.start + reference.delay for l in reference.lines)
    if not starts or not ref:
        return track.delay, 0.0
    best, best_score = 0, -1
    for off in range(-search_ms, search_ms + 1, 200):
        sc = _score(starts, ref, off, 400)
        if sc > best_score:
            best, best_score = off, sc
    # Refine with a tight tolerance; take the middle of the best-scoring plateau.
    fine = [(off, _score(starts, ref, off, 120)) for off in range(best - 800, best + 801, 10)]
    top = max(sc for _, sc in fine)
    tied = [off for off, sc in fine if sc == top]
    best = tied[len(tied) // 2]
    return best, _score(starts, ref, best, 400) / len(starts)
