import 'dart:typed_data';

/// PCM16 little-endian bytes → Float32 samples in [-1, 1).
Float32List pcm16ToFloats(Uint8List pcm) {
  final count = pcm.length ~/ 2;
  final out = Float32List(count);
  final bd = ByteData.sublistView(pcm);
  for (var i = 0; i < count; i++) {
    out[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
  }
  return out;
}

/// Float32 samples → PCM16 little-endian bytes. Values outside [-1, 1]
/// saturate at the full scale instead of wrapping.
Uint8List floatsToPcm16(Float32List samples) {
  final out = Uint8List(samples.length * 2);
  final bd = ByteData.sublistView(out);
  for (var i = 0; i < samples.length; i++) {
    var v = (samples[i] * 32767).round();
    if (v > 32767) v = 32767;
    if (v < -32768) v = -32768;
    bd.setInt16(i * 2, v, Endian.little);
  }
  return out;
}

/// Linear resampler between two sample rates — enough for the speaker
/// embedding front-end, which wants exactly 16 kHz whatever the capture ran
/// at (8 kHz from the wearable's pcm8 codec, 16 kHz from the phone mic).
Float32List resampleLinear(Float32List x, int fromRate, int toRate) {
  if (fromRate == toRate || x.isEmpty) return x;
  final n = (x.length * toRate / fromRate).round();
  final out = Float32List(n);
  final step = (x.length - 1) / (n > 1 ? n - 1 : 1);
  for (var i = 0; i < n; i++) {
    final pos = i * step;
    final i0 = pos.floor();
    final i1 = i0 + 1 < x.length ? i0 + 1 : i0;
    out[i] = x[i0] + (x[i1] - x[i0]) * (pos - i0);
  }
  return out;
}
