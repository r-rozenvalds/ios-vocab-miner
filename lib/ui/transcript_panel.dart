// Every line of the episode beside the video: the current line follows playback, i+1 lines (one unknown word) are
// marked, and a tap jumps to a line (paused), where its words can be tapped and mined as usual.
import 'package:material_ui/material_ui.dart';

import '../core/subtitles/model.dart';
import 'subtitle_view.dart';

class TranscriptPanel extends StatefulWidget {
  const TranscriptPanel({
    super.key,
    required this.track,
    required this.currentIndex,
    required this.marksFor,
    required this.unknownByLine,
    required this.summary,
    required this.onTapLine,
    required this.onClose,
  });

  final SubTrack track;
  final int currentIndex; // -1 between lines
  final List<WordMark> Function(String text) marksFor;
  final Map<int, int>? unknownByLine; // null while the episode is being analysed
  final String summary;
  final void Function(SubLine line) onTapLine;
  final VoidCallback onClose;

  @override
  State<TranscriptPanel> createState() => _TranscriptPanelState();
}

class _TranscriptPanelState extends State<TranscriptPanel> {
  final _scroll = ScrollController();
  final Map<int, GlobalKey> _keys = {};
  bool _i1Only = false;
  DateTime _userScrolled = DateTime(2000);

  List<SubLine> get _lines {
    final u = widget.unknownByLine;
    return _i1Only && u != null ? widget.track.lines.where((l) => u[l.index] == 1).toList() : widget.track.lines;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _follow(jump: true));
  }

  @override
  void didUpdateWidget(TranscriptPanel old) {
    super.didUpdateWidget(old);
    if (old.currentIndex != widget.currentIndex) WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Keeps the current line in view, unless the user scrolled the list in the last few seconds.
  void _follow({bool jump = false}) {
    if (!mounted || widget.currentIndex < 0 || !_scroll.hasClients) return;
    if (DateTime.now().difference(_userScrolled) < const Duration(seconds: 5)) return;
    final ctx = _keys[widget.currentIndex]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(ctx, alignment: 0.3, duration: jump ? Duration.zero : const Duration(milliseconds: 250));
      return;
    }
    // Not built yet: jump close by estimate, then align once it is.
    final i = _lines.indexWhere((l) => l.index >= widget.currentIndex);
    if (i < 0) return;
    final target = (i * 54.0 - 120).clamp(0.0, _scroll.position.maxScrollExtent);
    _scroll.jumpTo(target);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _keys[widget.currentIndex]?.currentContext;
      if (c != null) Scrollable.ensureVisible(c, alignment: 0.3);
    });
  }

  String _time(int ms) {
    final s = ms ~/ 1000;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final lines = _lines;
    final unknown = widget.unknownByLine;
    const base = TextStyle(color: Colors.white, fontSize: 16, height: 1.3);
    return Material(
      color: const Color(0xEE15171C),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 4, 0),
          child: Row(children: [
            const Text('Transcript', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(width: 8),
            FilterChip(
              label: const Text('i+1 only'),
              selected: _i1Only,
              onSelected: unknown == null ? null : (v) => setState(() => _i1Only = v),
              visualDensity: VisualDensity.compact,
            ),
            const Spacer(),
            IconButton(icon: const Icon(Icons.close, color: Colors.white70), onPressed: widget.onClose),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(unknown == null ? 'Analysing the episode…' : widget.summary,
                style: const TextStyle(color: Colors.white60, fontSize: 12)),
          ),
        ),
        const Divider(height: 1, color: Colors.white12),
        Expanded(
          child: NotificationListener<UserScrollNotification>(
            onNotification: (_) {
              _userScrolled = DateTime.now();
              return false;
            },
            child: ListView.builder(
              controller: _scroll,
              itemCount: lines.length,
              itemBuilder: (context, i) {
                final l = lines[i];
                final current = l.index == widget.currentIndex;
                final i1 = unknown?[l.index] == 1;
                return InkWell(
                  key: _keys.putIfAbsent(l.index, GlobalKey.new),
                  onTap: () => widget.onTapLine(l),
                  child: Container(
                    color: current ? const Color(0x33466EBE) : null,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(
                        width: 40,
                        child: Text(_time(widget.track.videoStart(l)),
                            style: const TextStyle(color: Colors.white38, fontSize: 12, height: 1.9)),
                      ),
                      Expanded(child: Text.rich(markedSpan(l.text, base, widget.marksFor(l.text)))),
                      if (i1)
                        Container(
                          margin: const EdgeInsets.only(left: 6, top: 2),
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(color: const Color(0xFF2E7D32), borderRadius: BorderRadius.circular(6)),
                          child: const Text('i+1', style: TextStyle(color: Colors.white, fontSize: 11)),
                        ),
                    ]),
                  ),
                );
              },
            ),
          ),
        ),
      ]),
    );
  }
}
