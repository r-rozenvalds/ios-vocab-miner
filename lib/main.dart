// Kagayaku Mobile: watch anime from TorBox, tap words in the Japanese subtitles to look them up, and add cards to
// AnkiMobile. See PLAN.md.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'app/services.dart';
import 'spike/log.dart';
import 'spike/spike_ui.dart';
import 'ui/library_screen.dart';

Future<void> main() async {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    MediaKit.ensureInitialized();
    await SpikeLog.instance.init();
    FlutterError.onError = (d) {
      log('Flutter error: ${d.exceptionAsString()}\n${d.stack}');
      FlutterError.presentError(d);
    };
    await Spike.settings.load();
    final services = await AppServices.init();
    Spike.server = services.mediaServer;
    runApp(const KagayakuApp());
  }, (e, st) => log('Uncaught: $e\n$st'));
}

class KagayakuApp extends StatefulWidget {
  const KagayakuApp({super.key});
  @override
  State<KagayakuApp> createState() => _KagayakuAppState();
}

class _KagayakuAppState extends State<KagayakuApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Launched by a link (e.g. a magnet link tapped in Safari): it arrives as the initial route, not as a push.
    final initial = WidgetsBinding.instance.platformDispatcher.defaultRouteName;
    if (initial != '/') _handleLink(Uri.tryParse(initial));
  }

  void _handleLink(Uri? uri) {
    if (uri == null) return;
    if (uri.scheme == 'magnet') {
      AppServices.instance.incomingMagnet.value = uri.toString();
    } else {
      AppServices.instance.cards.handleLink(uri);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    log('lifecycle: ${state.name}');
    if (state == AppLifecycleState.paused) AppServices.instance.settings.flush();
  }

  // kagayaku://… deep links (AnkiMobile's x-success) and magnet: links arrive here.
  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) async {
    final uri = routeInformation.uri;
    log('deep link received: ${uri.scheme == 'magnet' ? 'magnet link' : uri}');
    _handleLink(uri);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kagayaku',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF466EBE), brightness: Brightness.dark, useMaterial3: true),
      home: const LibraryScreen(),
      // A launch link (see initState) is not a route: always start at the library.
      onGenerateInitialRoutes: (_) => [MaterialPageRoute(builder: (_) => const LibraryScreen())],
    );
  }
}
