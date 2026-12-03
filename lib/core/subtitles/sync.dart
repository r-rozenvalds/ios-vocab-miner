// Estimate the timing offset between two subtitle tracks (e.g. a Netflix JP .srt vs. a BD-timed EN track).
// Port of desktop app/subtitles/sync.py.
import 'model.dart';

int _score(List<int> starts, List<int> ref, int offset, int tol) {
  var hits = 0;
  for (final s in starts) {
    final t = s + offset;
    final i = bisectLeft(ref, t - tol);
    if (i < ref.length && ref[i] <= t + tol) hits++;
  }
  return hits;
}

/// (delay to apply to [track] so it lines up with [reference], match ratio 0..1).
/// The reference's own delay is taken into account.
(int, double) estimateOffset(SubTrack track, SubTrack reference, {int searchMs = 60000}) {
  final starts = [for (final l in track.lines) l.start];
  final ref = [for (final l in reference.lines) l.start + reference.delay]..sort();
  if (starts.isEmpty || ref.isEmpty) return (track.delay, 0.0);
  var best = 0, bestScore = -1;
  for (var off = -searchMs; off <= searchMs; off += 200) {
    final sc = _score(starts, ref, off, 400);
    if (sc > bestScore) {
      best = off;
      bestScore = sc;
    }
  }
  // Refine with a tight tolerance; take the middle of the best-scoring plateau.
  final fine = [for (var off = best - 800; off <= best + 800; off += 10) (off, _score(starts, ref, off, 120))];
  final top = fine.map((f) => f.$2).reduce((a, b) => a > b ? a : b);
  final tied = [for (final (off, sc) in fine) if (sc == top) off];
  best = tied[tied.length ~/ 2];
  return (best, _score(starts, ref, best, 400) / starts.length);
}
