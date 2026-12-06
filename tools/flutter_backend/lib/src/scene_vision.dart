import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import 'model_profile.dart';
import 'provider_catalog.dart';
import 'provider_router.dart';

/// Upstream `describe_image` prompt, in the product language.
///
/// One first-person paragraph about the scene. Not OCR: do not read text
/// out of the frame.
const scenePrompt =
    '你是我的 AI 助手，正通过智能眼镜看眼前的世界。用第一人称、一段话描述正在发生的事。'
    '重点是人、他们的动作、关键物体和整体环境，以及气氛。'
    '不要逐字辨认画面里的文字，不要 markdown。';

/// Shown when the vision call fails. Empty model text stays empty and is
/// marked discarded, matching the upstream photo event.
const sceneDescribeFailed = '没能生成描述。';

/// Selected model if [ModelProfile] marks it multimodal, else the first
/// multimodal id on the card. OCR and text models are not in that list.
String? sceneModelFor(ResolvedChannel channel) {
  if (isMultimodalModel(channel.model)) return channel.model;
  final descriptor = descriptorOf(channel.id);
  final models = [...?descriptor?.staticModels['vision'], ...?descriptor?.staticModels['llm']];
  for (final id in models) {
    if (isMultimodalModel(id)) return id;
  }
  return null;
}

/// One OpenAI-compatible vision call. Throws when the channel has no scene
/// model, no base, or the HTTP call fails. [prompt] defaults to the single
/// photo prompt; the contact-sheet path passes [sheetPrompt].
Future<String> describeScene(
  ResolvedChannel channel,
  String imageB64, {
  http.Client? client,
  Duration timeout = const Duration(seconds: 20),
  String prompt = scenePrompt,
  int maxTokens = 150,
}) async {
  final model = sceneModelFor(channel);
  final base = channel.base.trim().replaceAll(RegExp(r'/+$'), '');
  if (model == null || base.isEmpty) {
    throw StateError('${channel.id}: no scene vision model');
  }
  final owned = client == null;
  final httpClient = client ?? http.Client();
  try {
    final res = await httpClient
        .post(
          Uri.parse('$base/chat/completions'),
          headers: {
            'content-type': 'application/json',
            if (channel.key != null && channel.key!.isNotEmpty) 'authorization': 'Bearer ${channel.key}',
          },
          body: jsonEncode({
            'model': model,
            'max_tokens': maxTokens,
            // Thinking-family models (the on-device Qwen lane) spend the
            // whole token budget on reasoning and return an empty content;
            // the Qwen chat template honours this switch, other servers
            // ignore the unknown field.
            'chat_template_kwargs': {'enable_thinking': false},
            'messages': [
              {
                'role': 'user',
                'content': [
                  {'type': 'text', 'text': prompt},
                  {
                    'type': 'image_url',
                    'image_url': {'url': 'data:image/jpeg;base64,$imageB64'},
                  },
                ],
              },
            ],
          }),
        )
        .timeout(timeout);
    if (res.statusCode != 200) {
      throw StateError('${channel.id}: vision ${res.statusCode}');
    }
    final decoded = jsonDecode(res.body);
    final choices = decoded is Map ? decoded['choices'] : null;
    if (choices is! List || choices.isEmpty) return '';
    final message = choices.first;
    if (message is! Map) return '';
    final content = message['message'];
    if (content is! Map) return '';
    var text = content['content'];
    // A server that kept thinking on (or ignored the switch) put the whole
    // reply in reasoning_content with an empty content — use it rather than
    // marking a described photo discarded.
    if (text is! String || text.isEmpty) {
      final reasoning = content['reasoning_content'];
      if (reasoning is String && reasoning.isNotEmpty) text = reasoning;
    }
    return text is String ? text.trim() : '';
  } finally {
    if (owned) httpClient.close();
  }
}

/// Walk the vision chain. Empty chain and total failure both throw so the
/// listen socket can mark the photo discarded. [prompt] and [maxTokens]
/// reach both the local surface and the cloud call; the contact-sheet path
/// passes [sheetPrompt] with a larger budget.
Future<String> describeSceneOnChain(
  ProviderRouter router,
  String imageB64, {
  http.Client? client,
  String prompt = scenePrompt,
  int maxTokens = 150,
}) async {
  final local = router.localScene;
  if (local != null) {
    final bytes = base64Decode(imageB64);
    for (final profile in kModelProfiles) {
      if (!profile.multimodal || !profile.id.startsWith('edge-llama-')) continue;
      try {
        return await local(profile.id, bytes, prompt);
      } catch (e) {
        // Keep trying the next multimodal id, but never swallow silently:
        // an on-device failure with no trace is unfixable from a device log.
        stderr.writeln('[vision] local ${profile.id} failed: $e');
      }
    }
  }
  final chain = router.resolve(ProviderCapability.vision);
  Object? last;
  for (final channel in chain) {
    final model = sceneModelFor(channel);
    if (model == null) continue;
    try {
      if (isLocalChannel(channel.id) || channel.base.trim().isEmpty) {
        final local = router.localScene;
        if (local == null) continue;
        return await local(model, base64Decode(imageB64), prompt);
      }
      return await describeScene(channel, imageB64, client: client, prompt: prompt, maxTokens: maxTokens);
    } catch (e) {
      stderr.writeln('[vision] channel ${channel.id} failed: $e');
      last = e;
    }
  }
  throw StateError('no usable vision channel: $last');
}

class _Partial {
  _Partial(this.parts, this.createdAt);
  final List<String?> parts;
  final DateTime createdAt;
}

// ---------------------------------------------------------------------------
// Contact-sheet batching (upstream omi's video lane, adapted to photo bursts).
//
// Upstream never feeds frames to a model one by one: it tiles at most
// MAX_SHEET_FRAMES frames into one numbered contact sheet so a clip costs one
// vision call (PR #22839: one image vs ~260 tokens/second for native video).
// Glasses photos arrive the same way — a burst of near-identical frames over
// seconds — so the same trade applies: one call per burst is faster and burns
// less battery than N identical-prefix forwards through the same weights.

/// One row per photo, `#n 描述`, so [parseSheetDescriptions] can split the
/// reply back onto each photo. Same voice as [scenePrompt]: first person, no
/// OCR, no markdown.
String sheetPrompt(int count) =>
    '你是我的 AI 助手，正通过智能眼镜看眼前的世界。下面的图片是连续拍摄的 $count 张照片拼成的网格，'
    '按从左到右、从上到下的顺序编号 1 到 $count，每格左上角标了编号。'
    '请逐格描述，输出 $count 行，每行格式「#编号 一段话描述」，描述该格中的人、动作、关键物体和整体环境。'
    '不要逐字辨认画面里的文字，不要 markdown，不要合并或跳过任何一格。';

/// Upstream-style contact sheet: [photos] (JPEG bytes) decoded, letterboxed
/// into [cellEdge]² cells, separated by [gap] white lines with the cell's
/// number drawn at its corner. Returns JPEG bytes.
///
/// shortcut: the cell number is drawn as a digit, which upstream also relies
/// on; if a small model misreads digits, switch to labelled row headers.
Uint8List buildContactSheet(List<Uint8List> photos, {int cellEdge = 384, int gap = 8, int jpegQuality = 85}) {
  if (photos.isEmpty) throw StateError('empty contact sheet');
  final columns = photos.length == 1 ? 1 : 2;
  final rows = (photos.length + columns - 1) ~/ columns;
  final sheet = img.Image(width: columns * cellEdge + (columns + 1) * gap, height: rows * cellEdge + (rows + 1) * gap);
  img.fillRect(sheet, x1: 0, y1: 0, x2: sheet.width - 1, y2: sheet.height - 1, color: img.ColorRgb8(255, 255, 255));
  for (var i = 0; i < photos.length; i++) {
    final decoded = img.decodeJpg(photos[i]);
    if (decoded == null) throw StateError('photo $i is not decodable JPEG');
    // Letterbox: scale to fit the cell, keep aspect, center on black.
    final scale = cellEdge / (decoded.width >= decoded.height ? decoded.width : decoded.height);
    final w = (decoded.width * scale).round().clamp(1, cellEdge);
    final h = (decoded.height * scale).round().clamp(1, cellEdge);
    final cell = img.copyResize(decoded, width: w, height: h);
    final cellCanvas = img.Image(width: cellEdge, height: cellEdge);
    img.fillRect(cellCanvas, x1: 0, y1: 0, x2: cellEdge - 1, y2: cellEdge - 1, color: img.ColorRgb8(0, 0, 0));
    img.compositeImage(cellCanvas, cell, dstX: (cellEdge - w) ~/ 2, dstY: (cellEdge - h) ~/ 2, dstW: w, dstH: h);
    final col = i % columns;
    final row = i ~/ columns;
    final dstX = gap + col * (cellEdge + gap);
    final dstY = gap + row * (cellEdge + gap);
    img.compositeImage(sheet, cellCanvas, dstX: dstX, dstY: dstY, dstW: cellEdge, dstH: cellEdge);
    // Number badge: white box with a black digit, large enough for a VLM.
    img.fillRect(sheet, x1: dstX, y1: dstY, x2: dstX + 31, y2: dstY + 31, color: img.ColorRgb8(255, 255, 255));
    img.drawString(sheet, '${i + 1}', font: img.arial24, x: dstX + 8, y: dstY + 5, color: img.ColorRgb8(0, 0, 0));
  }
  return img.encodeJpg(sheet, quality: jpegQuality);
}

/// Split a sheet reply back onto photos: `#1 …` … `#n …`. One line per photo
/// (leading `#` optional, `：`/`:`/`、` separator tolerated). Returns
/// `1 → description`; photos the reply skipped or mislabelled are absent
/// so the caller can fall back to describing that one photo alone.
Map<int, String> parseSheetDescriptions(String reply) {
  final out = <int, String>{};
  for (final raw in const LineSplitter().convert(reply)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final match =
        RegExp(r'^#?(\d{1,2})\s*[、:：.]\s*(.+)$').firstMatch(line) ?? RegExp(r'^#(\d{1,2})(.+)$').firstMatch(line);
    if (match == null) continue;
    final index = int.tryParse(match.group(1)!);
    final text = (match.group(2) ?? '').trim();
    if (index != null && index >= 1 && text.isNotEmpty) out[index] = text;
  }
  return out;
}

/// Reassembles `image_chunk` frames from the listen socket.
///
/// A bad frame is ignored. It must not close the socket: audio still flows
/// on the same connection. Caps match the old listen receiver closely enough
/// to drop a stuck photo without keeping every tick forever.
class ImageChunkAssembler {
  static const maxInFlight = 8;

  /// 8192-char base64 frames; cap large enough for a full-resolution 4K JPEG
  /// (~4-5 MB → ~6 MB base64 → ~800 frames). 64 dropped real photos silently.
  static const maxParts = 4096;
  static const ttl = Duration(seconds: 60);

  final Map<String, _Partial> _pending = {};

  void dropExpired([DateTime? now]) {
    final clock = now ?? DateTime.now();
    final expired = [
      for (final entry in _pending.entries)
        if (clock.difference(entry.value.createdAt) > ttl) entry.key,
    ];
    for (final id in expired) {
      _pending.remove(id);
    }
  }

  /// The joined base64 image when [msg] completes a photo, else null.
  String? add(Map<String, dynamic> msg) {
    dropExpired();
    final id = msg['id'];
    final index = msg['index'];
    final total = msg['total'];
    final data = msg['data'];
    if (id is! String || id.isEmpty) return null;
    if (index is! int || total is! int || data is! String) return null;
    if (total < 1 || total > maxParts || index < 0 || index >= total) return null;

    final existing = _pending[id];
    if (existing != null && existing.parts.length != total) return null;
    final partial = existing ?? _Partial(List<String?>.filled(total, null), DateTime.now());
    if (existing == null) {
      if (_pending.length >= maxInFlight) {
        _pending.remove(_pending.keys.first);
      }
      _pending[id] = partial;
    }
    partial.parts[index] = data;
    if (partial.parts.any((part) => part == null)) return null;
    _pending.remove(id);
    return partial.parts.join();
  }
}

Map<String, Object?> photoProcessingEvent(String tempId, String photoId) => {
  'type': 'photo_processing',
  'temp_id': tempId,
  'photo_id': photoId,
};

Map<String, Object?> photoDescribedEvent(String photoId, String description, {required bool discarded}) => {
  'type': 'photo_described',
  'photo_id': photoId,
  'description': description,
  'discarded': discarded,
};
