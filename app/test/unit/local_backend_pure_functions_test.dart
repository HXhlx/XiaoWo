import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/audio_convert.dart';
import 'package:omi/local_backend/local_llm_surface.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/local_backend/sensevoice_stt_surface.dart';
import 'package:omi/local_backend/sherpa_kws_surface.dart';
import 'package:omi/local_backend/sherpa_tts_surface.dart';
import 'package:omi/local_backend/wake_word.dart';

/// Pure helpers of the on-device provider surfaces. Every model-backed path
/// needs a device; these pin the logic that runs before any FFI does.
void main() {
  group('stripThink', () {
    test('removes a leading thinking block and keeps the answer', () {
      expect(stripThink('<think>先推理一下</think>你好，我是小蜗。'), '你好，我是小蜗。');
    });

    test('text without a block is returned unchanged', () {
      expect(stripThink('直接回答'), '直接回答');
    });

    test('a block that is not leading is still removed', () {
      expect(stripThink('你好<think>嗯</think>再见'), '你好再见');
    });

    test('an unterminated block keeps only the thinking content', () {
      expect(stripThink('<think>只是推理'), '只是推理');
    });
  });

  group('stripThinkStream', () {
    test('markers split across token boundaries are still handled', () async {
      final tokens = Stream<String>.fromIterable(['<th', 'ink>先推理', '</th', 'ink>答案']);
      expect(await stripThinkStream(tokens).toList(), ['答案']);
    });

    test('a stream that never opens a block passes through', () async {
      final tokens = Stream<String>.fromIterable(['你', '好']);
      expect(await stripThinkStream(tokens).toList(), ['你', '好']);
    });

    test('a hold-back prefix that never completes is flushed, not dropped', () async {
      final tokens = Stream<String>.fromIterable(['<th', '天气']);
      expect(await stripThinkStream(tokens).toList(), ['<th天气']);
    });
  });

  group('speakerIdOf', () {
    test('reads the trailing number of a voice id', () {
      expect(speakerIdOf('2'), 2);
      expect(speakerIdOf('melo-1'), 1);
      expect(speakerIdOf('zh_en:2'), 2);
    });

    test('falls back to speaker 0', () {
      expect(speakerIdOf(null), 0);
      expect(speakerIdOf(''), 0);
      expect(speakerIdOf('speaches-ai/piper-zh_CN-huayan-medium'), 0);
    });
  });

  group('needsCjkPunctuation', () {
    test('a bare CJK sentence wants punctuation', () {
      expect(needsCjkPunctuation('今天天气不错我们去公园吧'), isTrue);
    });

    test('already punctuated text is left alone', () {
      expect(needsCjkPunctuation('今天天气不错，我们去公园吧。'), isFalse);
    });

    test('short or non-CJK text is left alone', () {
      expect(needsCjkPunctuation('好的'), isFalse);
      expect(needsCjkPunctuation('hello world this is a test'), isFalse);
      expect(needsCjkPunctuation(''), isFalse);
    });
  });

  group('parseKeywordLabels', () {
    test('lists the display names of every phrase', () {
      expect(parseKeywordLabels(buildKwsKeywords(display: '小蜗', tokens: 'x iǎo w ō')), ['小蜗']);
    });

    test('ignores blank and malformed lines', () {
      expect(parseKeywordLabels('a b @甲\n\n没有分隔符\n c @ 乙 '), ['甲', '乙']);
    });
  });

  group('extractArchiveMembers', () {
    test('pulls named members out of a tar.bz2 by path tail', () {
      final tarBz2 = _tarBz2({
        'release-root/encoder.int8.onnx': [1, 2, 3],
        'release-root/tokens.txt': [9],
        'release-root/test_wavs/0.wav': [7, 7],
      });
      final out = extractArchiveMembers(tarBz2, {
        'encoder.int8.onnx': 'encoder.int8.onnx',
        'tokens.txt': 'tokens.txt',
      });
      expect(out, hasLength(2));
      expect(out[0], [1, 2, 3]);
      expect(out[1], [9]);
    });

    test('a missing member throws instead of yielding a half model', () {
      final tarBz2 = _tarBz2({'root/tokens.txt': [9]});
      expect(
        () => extractArchiveMembers(tarBz2, {'joiner.int8.onnx': 'joiner.int8.onnx'}),
        throwsA(isA<HttpException>()),
      );
    });
  });

  group('audio_convert', () {
    test('pcm16 ↔ float32 round trip', () {
      final pcm = Uint8List.fromList([0x00, 0x00, 0x00, 0x40, 0x00, 0xC0, 0x34, 0x12]);
      final floats = pcm16ToFloats(pcm);
      expect(floats, [0.0, 0.5, -0.5, 4660 / 32768]);
      final back = floatsToPcm16(floats);
      expect(back, [0x00, 0x00, 0x00, 0x40, 0x00, 0xC0, 0x34, 0x12]);
    });

    test('out-of-range floats saturate instead of wrapping', () {
      final back = floatsToPcm16(Float32List.fromList([1.5, -1.5]));
      expect(back, [0xFF, 0x7F, 0x00, 0x80]); // 32767, -32768
    });

    test('linear resample is identity at 1x and doubles the length at 2x', () {
      final x = Float32List.fromList([0.0, 1.0, 0.0]);
      expect(resampleLinear(x, 16000, 16000), same(x));
      final y = resampleLinear(x, 8000, 16000);
      expect(y.length, 6);
      expect(y[0], 0.0);
      expect(y[1], closeTo(0.4, 1e-6));
      expect(y[2], closeTo(0.8, 1e-6));
      expect(y[3], closeTo(0.8, 1e-6));
      expect(y[4], closeTo(0.4, 1e-6));
      expect(y[5], closeTo(0.0, 1e-6));
    });
  });
}

Uint8List _tarBz2(Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((name, bytes) => archive.addFile(ArchiveFile.bytes(name, bytes)));
  return BZip2Encoder().encodeBytes(TarEncoder().encode(archive));
}
