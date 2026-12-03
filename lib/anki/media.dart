// Card media: screenshot (scaled JPG), sentence audio (cut from the stream by a hidden mpv), word audio (iOS voice).
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:media_kit/media_kit.dart';

import '../spike/log.dart';
import '../spike/wav.dart';

/// Scales a JPG/PNG screenshot down to [width] px wide (never up) and re-encodes it as JPG.
Future<Uint8List> scaleScreenshot(Uint8List bytes, {int width = 640, int quality = 82}) => Isolate.run(() {
      final im = img.decodeImage(bytes);
      if (im == null) throw const FormatException('screenshot is not an image');
      final scaled = im.width > width ? img.copyResize(im, width: width, interpolation: img.Interpolation.average) : im;
      return img.encodeJpg(scaled, quality: quality);
    });

/// Reads any PCM WAV (16-bit or 32-bit float, any channels, header sizes possibly unfinished) and returns 16-bit
/// mono WAV, the format every Anki client plays.
Uint8List normalizeWav(Uint8List wav) {
  final b = ByteData.sublistView(wav);
  String tag(int o) => String.fromCharCodes(wav.sublist(o, o + 4));
  if (wav.length < 12 || tag(0) != 'RIFF' || tag(8) != 'WAVE') throw const FormatException('not a WAV file');
  int? format, channels, rate, bits;
  var off = 12;
  while (off + 8 <= wav.length) {
    final id = tag(off);
    var size = b.getUint32(off + 4, Endian.little);
    final body = off + 8;
    if (id == 'fmt ') {
      format = b.getUint16(body, Endian.little);
      channels = b.getUint16(body + 2, Endian.little);
      rate = b.getUint32(body + 4, Endian.little);
      bits = b.getUint16(body + 14, Endian.little);
      if (format == 0xFFFE && size >= 26) format = b.getUint16(body + 24, Endian.little); // WAVE_FORMAT_EXTENSIBLE
    } else if (id == 'data') {
      if (format == null) throw const FormatException('WAV data before fmt');
      // An unfinished file (writer not closed) has a placeholder size: take what is there.
      if (size == 0 || body + size > wav.length) size = wav.length - body;
      final bytesPer = bits! ~/ 8;
      final frame = bytesPer * channels!;
      final frames = size ~/ frame;
      final out = Int16List(frames);
      for (var i = 0; i < frames; i++) {
        var sum = 0.0;
        for (var c = 0; c < channels; c++) {
          final p = body + i * frame + c * bytesPer;
          if (format == 3 && bits == 32) {
            sum += b.getFloat32(p, Endian.little).clamp(-1.0, 1.0) * 32767;
          } else if (format == 1 && bits == 16) {
            sum += b.getInt16(p, Endian.little);
          } else if (format == 1 && bits == 32) {
            sum += b.getInt32(p, Endian.little) / 65536;
          } else if (format == 1 && bits == 24) {
            final v = b.getUint8(p) | (b.getUint8(p + 1) << 8) | (b.getInt8(p + 2) << 16);
            sum += v / 256;
          } else {
            throw FormatException('unsupported WAV format $format/$bits bit');
          }
        }
        out[i] = (sum / channels).round().clamp(-32768, 32767);
      }
      return encodeWav(out, rate!);
    }
    off = body + size + (size & 1);
  }
  throw const FormatException('WAV without data');
}

/// Cuts sentence audio from a video URL with a hidden mpv: no video, audio written by mpv's PCM output (faster than
/// real time), resampled to 24 kHz mono. One clip at a time; each opens the stream itself (2–6 s over the network),
/// which is fine because cards wait in the queue anyway.
class SentenceClipper {
  SentenceClipper(this.workDir);
  final Directory workDir;
  Future<void> _last = Future.value();

  Future<Uint8List> clip(String url, {required int startMs, required int endMs, String? audioTrack}) {
    final job = _last.then((_) => _clip(url, startMs, endMs, audioTrack));
    _last = job.then((_) {}, onError: (_) {});
    return job;
  }

  Future<Uint8List> _clip(String url, int startMs, int endMs, String? audioTrack) async {
    final sw = Stopwatch()..start();
    await workDir.create(recursive: true);
    final out = File('${workDir.path}/clip_${DateTime.now().microsecondsSinceEpoch}.wav');
    final player = Player(configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn));
    final logSub = player.stream.log.listen((l) => log('clip mpv ${l.level} ${l.prefix}: ${l.text.trim()}'));
    try {
      final mpv = player.platform as NativePlayer;
      final props = {
        'vid': 'no',
        'sid': 'no',
        'ao': 'pcm',
        'ao-pcm-file': out.path,
        'ao-pcm-waveheader': 'yes',
        'audio-channels': 'mono',
        'audio-samplerate': '24000',
        'audio-format': 's16',
        'volume': '100',
        'start': (startMs / 1000).toStringAsFixed(3),
        'end': (endMs / 1000).toStringAsFixed(3),
        'aid': (audioTrack == null || audioTrack == 'auto' || audioTrack == 'no') ? 'auto' : audioTrack,
      };
      for (final e in props.entries) {
        await mpv.setProperty(e.key, e.value);
      }
      final done = player.stream.completed.firstWhere((c) => c).timeout(const Duration(seconds: 60));
      await player.open(Media(url));
      await done;
    } finally {
      await logSub.cancel();
      await player.dispose();
    }
    // mpv finishes the file when the audio output closes; wait until its size settles.
    var last = -1;
    for (var i = 0; i < 30; i++) {
      final len = await out.exists() ? await out.length() : -1;
      if (len > 44 && len == last) break;
      last = len;
      await Future.delayed(const Duration(milliseconds: 100));
    }
    if (!await out.exists()) throw StateError('mpv wrote no audio');
    final wav = normalizeWav(await out.readAsBytes());
    await out.delete();
    log('clip ${(startMs / 1000).toStringAsFixed(1)}–${(endMs / 1000).toStringAsFixed(1)} s: '
        '${wav.length ~/ 1024} KB in ${sw.elapsedMilliseconds} ms');
    return wav;
  }
}

/// Word audio with an iOS Japanese voice (native channel in AppDelegate.swift).
class WordVoice {
  static const _ch = MethodChannel('kagayaku/tts');
  Future<void> _last = Future.value();

  static bool get supported => Platform.isIOS;

  Future<List<Map<String, dynamic>>> voices() async =>
      ((await _ch.invokeListMethod<Map>('voices')) ?? const []).map((m) => m.cast<String, dynamic>()).toList();

  Future<Uint8List> speak(String text, {String? voice}) {
    final job = _last.then((_) => _speak(text, voice));
    _last = job.then((_) {}, onError: (_) {});
    return job;
  }

  Future<Uint8List> _speak(String text, String? voice) async {
    final r = await _ch
        .invokeMapMethod<String, dynamic>('synthesize', {'text': text, 'voice': voice ?? ''})
        .timeout(const Duration(seconds: 15));
    final pcm = r?['pcm'] as Uint8List?;
    final rate = (r?['rate'] as num?)?.round() ?? 0;
    if (pcm == null || pcm.isEmpty || rate == 0) throw StateError('the voice produced no audio');
    final samples = Int16List.view(Uint8List.fromList(pcm).buffer, 0, pcm.length ~/ 2);
    return encodeWav(samples, rate);
  }
}
