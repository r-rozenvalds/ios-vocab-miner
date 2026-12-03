import 'dart:math';
import 'dart:typed_data';

/// 16-bit PCM mono WAV. Used for test tones now and for decoded sentence clips later.
Uint8List encodeWav(Int16List samples, int sampleRate) {
  final dataLen = samples.length * 2;
  final b = ByteData(44 + dataLen);
  void str(int off, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(off + i, s.codeUnitAt(i));
    }
  }

  str(0, 'RIFF');
  b.setUint32(4, 36 + dataLen, Endian.little);
  str(8, 'WAVE');
  str(12, 'fmt ');
  b.setUint32(16, 16, Endian.little); // fmt chunk size
  b.setUint16(20, 1, Endian.little); // PCM
  b.setUint16(22, 1, Endian.little); // mono
  b.setUint32(24, sampleRate, Endian.little);
  b.setUint32(28, sampleRate * 2, Endian.little); // byte rate
  b.setUint16(32, 2, Endian.little); // block align
  b.setUint16(34, 16, Endian.little); // bits per sample
  str(36, 'data');
  b.setUint32(40, dataLen, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    b.setInt16(44 + i * 2, samples[i], Endian.little);
  }
  return b.buffer.asUint8List();
}

/// A short two-note chime, so the test card's audio is recognisable.
Uint8List testChime({int sampleRate = 24000}) {
  final n = (sampleRate * 0.8).round();
  final s = Int16List(n);
  for (var i = 0; i < n; i++) {
    final t = i / sampleRate;
    final f = t < 0.4 ? 660.0 : 880.0;
    final env = exp(-4 * (t % 0.4));
    s[i] = (sin(2 * pi * f * t) * env * 12000).round();
  }
  return encodeWav(s, sampleRate);
}
