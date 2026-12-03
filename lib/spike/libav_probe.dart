// Spike S3: can Dart call the FFmpeg libraries media_kit ships for iOS, and seek+read a remote MKV fast?
//
// Only plain functions and two stable struct fields are used here (AVCodec.name at offset 0, AVPacket.stream_index
// at offset 36, unchanged since FFmpeg 5), so this needs no generated bindings. The real clip extractor comes later.
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

typedef _VersionC = Uint32 Function();
typedef _VersionD = int Function();
typedef _IntVoidC = Int32 Function();
typedef _IntVoidD = int Function();
typedef _OpenC = Int32 Function(Pointer<Pointer<Void>>, Pointer<Utf8>, Pointer<Void>, Pointer<Pointer<Void>>);
typedef _OpenD = int Function(Pointer<Pointer<Void>>, Pointer<Utf8>, Pointer<Void>, Pointer<Pointer<Void>>);
typedef _FindInfoC = Int32 Function(Pointer<Void>, Pointer<Pointer<Void>>);
typedef _FindInfoD = int Function(Pointer<Void>, Pointer<Pointer<Void>>);
typedef _BestC = Int32 Function(Pointer<Void>, Int32, Int32, Int32, Pointer<Pointer<Void>>, Int32);
typedef _BestD = int Function(Pointer<Void>, int, int, int, Pointer<Pointer<Void>>, int);
typedef _SeekC = Int32 Function(Pointer<Void>, Int32, Int64, Int32);
typedef _SeekD = int Function(Pointer<Void>, int, int, int);
typedef _PktAllocC = Pointer<Uint8> Function();
typedef _PktAllocD = Pointer<Uint8> Function();
typedef _ReadC = Int32 Function(Pointer<Void>, Pointer<Uint8>);
typedef _ReadD = int Function(Pointer<Void>, Pointer<Uint8>);
typedef _UnrefC = Void Function(Pointer<Uint8>);
typedef _UnrefD = void Function(Pointer<Uint8>);
typedef _PktFreeC = Void Function(Pointer<Pointer<Uint8>>);
typedef _PktFreeD = void Function(Pointer<Pointer<Uint8>>);
typedef _CloseC = Void Function(Pointer<Pointer<Void>>);
typedef _CloseD = void Function(Pointer<Pointer<Void>>);
typedef _StrErrC = Int32 Function(Int32, Pointer<Utf8>, Size);
typedef _StrErrD = int Function(int, Pointer<Utf8>, int);

const _avmediaTypeAudio = 1;
const _avseekFlagBackward = 1;

/// Finds a symbol in the already-loaded process (libmpv links FFmpeg), else opens the framework.
class _Libs {
  _Libs() {
    final candidates = <DynamicLibrary Function()>[
      DynamicLibrary.process,
      if (Platform.isIOS || Platform.isMacOS) ...[
        () => DynamicLibrary.open('Avformat.framework/Avformat'),
        () => DynamicLibrary.open('Avcodec.framework/Avcodec'),
        () => DynamicLibrary.open('Avutil.framework/Avutil'),
      ],
    ];
    for (final open in candidates) {
      try {
        libs.add(open());
      } catch (e) {
        errors.add('$e');
      }
    }
  }

  final List<DynamicLibrary> libs = [];
  final List<String> errors = [];

  DynamicLibrary lib(String name) {
    for (final l in libs) {
      if (l.providesSymbol(name)) return l;
    }
    throw StateError('symbol $name not found (${errors.join('; ')})');
  }
}

String _ver(int v) => '${v >> 16}.${(v >> 8) & 0xff}.${v & 0xff}';

/// Opens [url], probes it, seeks to [seekSeconds] (skipped if negative) and reads up to [packets] audio packets,
/// timing each step.
Future<String> probeLibav(String url, {int seekSeconds = 600, int packets = 300}) =>
    Isolate.run(() => _probe(url, seekSeconds, packets));

String _probe(String url, int seekSeconds, int packets) {
  final out = StringBuffer();
  final _Libs l;
  try {
    l = _Libs();
    final avformatVersion = l.lib('avformat_version').lookupFunction<_VersionC, _VersionD>('avformat_version');
    final avcodecVersion = l.lib('avcodec_version').lookupFunction<_VersionC, _VersionD>('avcodec_version');
    out.writeln('libavformat ${_ver(avformatVersion())}, libavcodec ${_ver(avcodecVersion())}');
  } catch (e) {
    return 'FFmpeg symbols not reachable from Dart: $e';
  }
  if (url.isEmpty) return '${out}No URL given: symbol check only.';

  final networkInit = l.lib('avformat_network_init').lookupFunction<_IntVoidC, _IntVoidD>('avformat_network_init');
  final open = l.lib('avformat_open_input').lookupFunction<_OpenC, _OpenD>('avformat_open_input');
  final findInfo = l.lib('avformat_find_stream_info').lookupFunction<_FindInfoC, _FindInfoD>('avformat_find_stream_info');
  final best = l.lib('av_find_best_stream').lookupFunction<_BestC, _BestD>('av_find_best_stream');
  final seek = l.lib('av_seek_frame').lookupFunction<_SeekC, _SeekD>('av_seek_frame');
  final pktAlloc = l.lib('av_packet_alloc').lookupFunction<_PktAllocC, _PktAllocD>('av_packet_alloc');
  final read = l.lib('av_read_frame').lookupFunction<_ReadC, _ReadD>('av_read_frame');
  final unref = l.lib('av_packet_unref').lookupFunction<_UnrefC, _UnrefD>('av_packet_unref');
  final pktFree = l.lib('av_packet_free').lookupFunction<_PktFreeC, _PktFreeD>('av_packet_free');
  final close = l.lib('avformat_close_input').lookupFunction<_CloseC, _CloseD>('avformat_close_input');
  final strerr = l.lib('av_strerror').lookupFunction<_StrErrC, _StrErrD>('av_strerror');

  String err(int code) {
    final buf = calloc<Uint8>(256).cast<Utf8>();
    strerr(code, buf, 256);
    final s = buf.toDartString();
    calloc.free(buf);
    return '$code ($s)';
  }

  networkInit();
  final ctxPtr = calloc<Pointer<Void>>();
  final cUrl = url.toNativeUtf8();
  final decoder = calloc<Pointer<Void>>();
  final pktPtr = calloc<Pointer<Uint8>>();
  final sw = Stopwatch()..start();
  try {
    var r = open(ctxPtr, cUrl, nullptr, nullptr);
    if (r < 0) return '${out}avformat_open_input failed: ${err(r)}';
    out.writeln('open: ${sw.elapsedMilliseconds} ms');
    final ctx = ctxPtr.value;

    sw.reset();
    r = findInfo(ctx, nullptr);
    if (r < 0) return '${out}find_stream_info failed: ${err(r)}';
    out.writeln('find_stream_info: ${sw.elapsedMilliseconds} ms');

    final audio = best(ctx, _avmediaTypeAudio, -1, -1, decoder, 0);
    if (audio < 0) return '${out}no audio stream: ${err(audio)}';
    final codecName = decoder.value == nullptr ? '?' : decoder.value.cast<Pointer<Utf8>>().value.toDartString();
    out.writeln('best audio stream #$audio, decoder "$codecName"');

    if (seekSeconds >= 0) {
      sw.reset();
      r = seek(ctx, -1, seekSeconds * 1000000, _avseekFlagBackward);
      if (r < 0) return '${out}seek failed: ${err(r)}';
      out.writeln('seek to ${seekSeconds}s: ${sw.elapsedMilliseconds} ms');
    }

    sw.reset();
    pktPtr.value = pktAlloc();
    final pkt = pktPtr.value;
    var audioPkts = 0, otherPkts = 0;
    while (audioPkts < packets) {
      r = read(ctx, pkt);
      if (r < 0) {
        out.writeln('read stopped: ${err(r)}');
        break;
      }
      final streamIndex = (pkt + 36).cast<Int32>().value;
      if (streamIndex == audio) {
        audioPkts++;
      } else {
        otherPkts++;
      }
      unref(pkt);
    }
    out.writeln('read $audioPkts audio + $otherPkts other packets: ${sw.elapsedMilliseconds} ms');
    return out.toString().trimRight();
  } finally {
    if (ctxPtr.value != nullptr) close(ctxPtr);
    if (pktPtr.value != nullptr) pktFree(pktPtr);
    calloc.free(pktPtr);
    calloc.free(decoder);
    calloc.free(cUrl);
    calloc.free(ctxPtr);
  }
}
