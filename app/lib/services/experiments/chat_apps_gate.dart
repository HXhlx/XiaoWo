import 'dart:convert';

import 'package:flutter/foundation.dart';

/// The chat apps Omi can be reached from. [wireId] is the backend's `channel` value.
enum ChatChannel {
  telegram('telegram', 'Telegram'),
  imessage('imessage', 'iMessage'),
  whatsapp('whatsapp', 'WhatsApp');

  const ChatChannel(this.wireId, this.displayName);

  final String wireId;

  /// Brand name; never translated.
  final String displayName;

  static ChatChannel? fromWire(String id) {
    for (final channel in values) {
      if (channel.wireId == id) return channel;
    }
    return null;
  }
}

/// Where Omi answers on one channel: the backend provider id the link proof is minted for and the
/// address a person opens (Telegram bot username, iMessage phone number or address).
@immutable
class ChatChannelEndpoint {
  const ChatChannelEndpoint({required this.provider, required this.address});

  final String provider;
  final String address;
}

/// Client gate for the chat apps surface. The backend stays the authority (cohort, Pro entitlement
/// and the kill switch); this only decides whether to show the entry and which addresses to open.
///
/// The link-proof response carries `deep_link` and `address` when the server is configured.
/// The Omi flag payload is only the fallback, and it still names the provider used to mint:
/// `{"telegram": {"provider": "telegram", "address": "<bot username>"},
/// "imessage": {"provider": "<provider>", "address": "+1..."}, "whatsapp": {...}}`. A channel without an address
/// is not offered. Fail-closed: no analytics identity, a slow read or a malformed payload all mean
/// off.
@immutable
class ChatAppsConfig {
  const ChatAppsConfig({required this.enabled, this.endpoints = const {}});

  static const off = ChatAppsConfig(enabled: false);

  final bool enabled;
  final Map<ChatChannel, ChatChannelEndpoint> endpoints;

  ChatChannelEndpoint? endpoint(ChatChannel channel) => enabled ? endpoints[channel] : null;

  /// Parses a flag payload, which the store returns as a decoded map or as a JSON string.
  static ChatAppsConfig fromPayload({required bool enabled, Object? payload}) {
    if (!enabled) return off;
    Object? value = payload;
    if (value is String) {
      try {
        value = jsonDecode(value);
      } on FormatException {
        value = null;
      }
    }
    final endpoints = <ChatChannel, ChatChannelEndpoint>{};
    if (value is Map) {
      for (final channel in ChatChannel.values) {
        final row = value[channel.wireId];
        if (row is! Map) continue;
        final provider = row['provider'];
        final address = row['address'];
        if (provider is String && _wireId.hasMatch(provider) && address is String && address.trim().isNotEmpty) {
          endpoints[channel] = ChatChannelEndpoint(
            provider: provider,
            address: address.trim(),
          );
        }
      }
    }
    return ChatAppsConfig(enabled: true, endpoints: endpoints);
  }

  static final _wireId = RegExp(r'^[a-z0-9_-]{1,80}$');
}

abstract final class ChatAppsGate {
  /// Retained private-channel boundary key. The public rollout itself is retired and stays off.
  static const allChannelsFlag = _PrivateChatChannels.enabledFlag;

  static Future<ChatAppsConfig> read({
    Future<bool> Function(String key)? readFlag,
    Future<Object?> Function(String key)? readPayload,
  }) async =>
      ChatAppsConfig.off;
}

/// Permanent private-channel boundary; the public key exposes only Telegram.
abstract final class _PrivateChatChannels {
  static const enabledFlag = 'mobile-chat-apps-all-channels';
}
