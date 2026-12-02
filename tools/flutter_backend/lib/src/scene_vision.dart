import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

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
  final models = [
    ...?descriptor?.staticModels['vision'],
    ...?descriptor?.staticModels['llm'],
  ];
  for (final id in models) {
    if (isMultimodalModel(id)) return id;
  }
  return null;
}

/// One OpenAI-compatible vision call. Throws when the channel has no scene
/// model, no base, or the HTTP call fails.
Future<String> describeScene(
  ResolvedChannel channel,
  String imageB64, {
  http.Client? client,
  Duration timeout = const Duration(seconds: 20),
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
            'max_tokens': 150,
            'messages': [
              {
                'role': 'user',
                'content': [
                  {'type': 'text', 'text': scenePrompt},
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
    final text = content['content'];
    return text is String ? text.trim() : '';
  } finally {
    if (owned) httpClient.close();
  }
}

/// Walk the vision chain. Empty chain and total failure both throw so the
/// listen socket can mark the photo discarded.
Future<String> describeSceneOnChain(
  ProviderRouter router,
  String imageB64, {
  http.Client? client,
}) async {
  final local = router.localScene;
  if (local != null) {
    final bytes = base64Decode(imageB64);
    for (final profile in kModelProfiles) {
      if (!profile.multimodal || !profile.id.startsWith('edge-llama-')) continue;
      try {
        return await local(profile.id, bytes);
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
        return await local(model, base64Decode(imageB64));
      }
      return await describeScene(channel, imageB64, client: client);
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
