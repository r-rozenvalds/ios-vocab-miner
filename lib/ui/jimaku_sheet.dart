// Find Japanese subtitles on Jimaku: enter the API key once, search by show name, pick the episode's file.
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app/services.dart';
import '../subs/jimaku.dart';
import '../torbox/client.dart' show fmtSize;

/// Returns the chosen entry and file, or null.
Future<(JimakuEntry, JimakuFile)?> pickJimakuFile(BuildContext context, {required String query, int? episode, String videoName = ''}) =>
    Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _JimakuScreen(query: query, episode: episode, videoName: videoName),
    ));

class _JimakuScreen extends StatefulWidget {
  const _JimakuScreen({required this.query, this.episode, this.videoName = ''});
  final String query, videoName;
  final int? episode;
  @override
  State<_JimakuScreen> createState() => _JimakuScreenState();
}

class _JimakuScreenState extends State<_JimakuScreen> {
  final _settings = AppServices.instance.settings;
  late final _queryCtl = TextEditingController(text: widget.query);
  final _keyCtl = TextEditingController();
  List<JimakuEntry>? _entries;
  JimakuEntry? _entry;
  List<JimakuFile>? _files;
  bool _allEpisodes = false;
  bool _busy = false;
  String? _error;

  JimakuClient get _client => JimakuClient(_settings.jimakuKey);

  @override
  void initState() {
    super.initState();
    if (_settings.jimakuKey.isNotEmpty) _search();
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f();
    } catch (e) {
      _error = '$e';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _search() => _run(() async {
        _entry = null;
        _files = null;
        _entries = await _client.search(_queryCtl.text.trim());
      });

  Future<void> _open(JimakuEntry e, {bool all = false}) => _run(() async {
        _entry = e;
        _allEpisodes = all || widget.episode == null;
        var files = await _client.files(e.id, episode: _allEpisodes ? null : widget.episode);
        if (files.isEmpty && !_allEpisodes) {
          // Numbering differs (e.g. season 2 counted from 13) or the entry has one season zip: show everything.
          _allEpisodes = true;
          files = await _client.files(e.id);
        }
        _files = rankForEpisode(files.where((f) => f.isSubtitle || f.isArchive).toList(), (f) => f.name,
            _allEpisodes ? null : widget.episode, videoName: widget.videoName);
      });

  @override
  Widget build(BuildContext context) {
    final noKey = _settings.jimakuKey.isEmpty;
    return Scaffold(
      appBar: AppBar(
        leading: _entry != null
            ? IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => setState(() => _entry = _files = null))
            : null,
        title: Text(_entry?.display ?? 'Jimaku subtitles', maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (!noKey)
            PopupMenuButton<String>(
              onSelected: (_) => setState(() => _settings.jimakuKey = ''),
              itemBuilder: (_) => const [PopupMenuItem(value: 'key', child: Text('Change API key'))],
            ),
        ],
      ),
      body: SafeArea(child: noKey ? _keyForm() : _body()),
    );
  }

  Widget _keyForm() => ListView(padding: const EdgeInsets.all(24), children: [
        const Text('Jimaku has Japanese subtitle files for most anime. It needs a free API key:'),
        const SizedBox(height: 8),
        TextButton.icon(
          icon: const Icon(Icons.open_in_new),
          label: const Text('jimaku.cc → log in → Account → API key'),
          onPressed: () => launchUrl(Uri.parse('https://jimaku.cc/account'), mode: LaunchMode.externalApplication),
        ),
        TextField(controller: _keyCtl, obscureText: true, decoration: const InputDecoration(labelText: 'API key')),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: () {
            if (_keyCtl.text.trim().isEmpty) return;
            setState(() => _settings.jimakuKey = _keyCtl.text);
            _search();
          },
          child: const Text('Save and search'),
        ),
      ]);

  Widget _body() {
    final entry = _entry;
    return Column(children: [
      if (entry == null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: TextField(
            controller: _queryCtl,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _search(),
            decoration: InputDecoration(
              labelText: 'Show name',
              suffixIcon: IconButton(icon: const Icon(Icons.search), onPressed: _search),
            ),
          ),
        ),
      if (_busy) const LinearProgressIndicator(),
      if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: const TextStyle(color: Colors.redAccent))),
      Expanded(child: entry == null ? _entryList() : _fileList(entry)),
    ]);
  }

  Widget _entryList() {
    final entries = _entries;
    if (entries == null) return const SizedBox.shrink();
    if (entries.isEmpty) {
      return const Center(child: Text('Nothing found. Try the romaji or a shorter name.'));
    }
    return ListView(children: [
      for (final e in entries)
        ListTile(
          title: Text(e.display),
          subtitle: e.japaneseName != null ? Text(e.japaneseName!) : null,
          onTap: () => _open(e),
        ),
    ]);
  }

  Widget _fileList(JimakuEntry entry) {
    final files = _files;
    if (files == null) return const SizedBox.shrink();
    return ListView(children: [
      ListTile(
        dense: true,
        title: Text(_allEpisodes
            ? 'All files${widget.episode != null ? ' (episode ${widget.episode} not tagged separately)' : ''}'
            : 'Files for episode ${widget.episode}'),
        trailing: _allEpisodes ? null : TextButton(onPressed: () => _open(entry, all: true), child: const Text('Show all')),
      ),
      if (files.isEmpty) const ListTile(title: Text('No subtitle files in this entry.')),
      for (final f in files)
        ListTile(
          leading: Icon(f.isArchive ? Icons.folder_zip : Icons.subtitles),
          title: Text(f.name, maxLines: 3, overflow: TextOverflow.ellipsis),
          subtitle: Text(fmtSize(f.size)),
          onTap: () => Navigator.pop(context, (entry, f)),
        ),
    ]);
  }
}
