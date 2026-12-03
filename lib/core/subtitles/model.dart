// Subtitle data model. Port of desktop app/subtitles/model.py.

class SubLine {
  SubLine(this.index, this.start, this.end, this.text);
  int index;
  final int start; // ms (track time, before delay)
  final int end;
  String text; // plain text, "\n" for line breaks
}

class SubTrack {
  SubTrack(List<SubLine> lines, {this.language = '', this.title = '', this.source = '', this.delay = 0})
      : lines = _sorted(lines) {
    for (var i = 0; i < this.lines.length; i++) {
      this.lines[i].index = i;
    }
    _starts = [for (final l in this.lines) l.start];
  }

  final List<SubLine> lines;
  String language; // ja, en, ''
  String title;
  String source; // file name, torrent file id or embedded:<n>
  int delay; // ms; positive = subtitles shown later
  late final List<int> _starts;

  static List<SubLine> _sorted(List<SubLine> lines) {
    // Stable sort by (start, end), like Python's list.sort.
    final indexed = [for (var i = 0; i < lines.length; i++) (i, lines[i])];
    indexed.sort((a, b) {
      var c = a.$2.start.compareTo(b.$2.start);
      if (c != 0) return c;
      c = a.$2.end.compareTo(b.$2.end);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
    return [for (final x in indexed) x.$2];
  }

  SubLine? lineAt(int videoMs) {
    final t = videoMs - delay;
    var i = bisectRight(_starts, t) - 1;
    // Several lines may overlap; take the latest-starting one that is still active.
    while (i >= 0) {
      final l = lines[i];
      if (l.start <= t && t < l.end) return l;
      if (t - l.start > 30000) break;
      i--;
    }
    return null;
  }

  int nearestIndex(int videoMs) {
    final i = bisectRight(_starts, videoMs - delay) - 1;
    return i < 0 ? 0 : i;
  }

  /// Lines overlapping [startMs, endMs] in video time by at least [minRatio] of the shorter span.
  List<SubLine> overlapping(int startMs, int endMs, {double minRatio = 0.3}) {
    final out = <SubLine>[];
    final a0 = startMs - delay, a1 = endMs - delay;
    var i = bisectLeft(_starts, a0 - 30000);
    while (i < lines.length && lines[i].start < a1) {
      final l = lines[i];
      final ov = (a1 < l.end ? a1 : l.end) - (a0 > l.start ? a0 : l.start);
      final s1 = a1 - a0, s2 = l.end - l.start;
      final shorter = (s1 < s2 ? s1 : s2) < 1 ? 1 : (s1 < s2 ? s1 : s2);
      if (ov > 0 && ov / shorter >= minRatio) out.add(l);
      i++;
    }
    return out;
  }

  int videoStart(SubLine line) => line.start + delay;
  int videoEnd(SubLine line) => line.end + delay;
}

int bisectRight(List<int> a, int x) {
  var lo = 0, hi = a.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (x < a[mid]) {
      hi = mid;
    } else {
      lo = mid + 1;
    }
  }
  return lo;
}

int bisectLeft(List<int> a, int x) {
  var lo = 0, hi = a.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (a[mid] < x) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}
