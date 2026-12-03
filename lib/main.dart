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

  // kagayaku://… deep links (AnkiMobile's x-success) arrive here.
  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) async {
    log('deep link received: ${routeInformation.uri}');
    AppServices.instance.cards.handleLink(routeInformation.uri);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kagayaku',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF466EBE), brightness: Brightness.dark, useMaterial3: true),
      home: const LibraryScreen(),
    );
  }
}
