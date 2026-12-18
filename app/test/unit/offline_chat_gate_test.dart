import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/env/env.dart';
import 'package:omi/pages/chat/offline_chat_gate.dart';

import '../helpers/home_fixture_env.dart';

ProviderApi _api({
  required Map<String, Object?> settings,
  required Map<String, Object?> active,
  void Function(String path)? onCall,
}) =>
    ProviderApi(
      send: (method, path, body) async {
        onCall?.call('$method $path');
        final payload = switch (path) {
          'v1/provider/settings' => settings,
          'v1/provider/active' => active,
          _ => null,
        };
        if (payload == null) return http.Response('{"detail":"Not Found"}', 404);
        return http.Response(jsonEncode(payload), 200, headers: {'content-type': 'application/json'});
      },
    );

Map<String, Object?> _settings({String primary = 'local-llm', Map<String, String>? selected}) => {
      'version': 1,
      'accounts': [
        {
          'id': 'local-llm',
          if (selected != null) 'selectedModels': selected,
        },
      ],
      'routing': {
        'llm': {'primary': primary, 'fallbacks': <String>[]},
      },
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => Env.init(HomeFixtureEnv()));

  test('offline chat is allowed only for the local fork with a ready model', () {
    expect(allowsOfflineChat(localFork: true, localModelReady: true), isTrue);
    expect(allowsOfflineChat(localFork: false, localModelReady: true), isFalse);
    expect(allowsOfflineChat(localFork: true, localModelReady: false), isFalse);
  });

  test('only loopback API bases count as the local backend', () {
    expect(isLoopbackBackendUrl('http://127.0.0.1:8000/'), isTrue);
    expect(isLoopbackBackendUrl('http://localhost:8000/'), isTrue);
    expect(isLoopbackBackendUrl('http://[::1]:8000/'), isTrue);
    expect(isLoopbackBackendUrl('https://api.omiapi.com/'), isFalse);
    expect(isLoopbackBackendUrl('http://192.168.1.20:8000/'), isFalse);
    expect(isLoopbackBackendUrl(null), isFalse);
  });

  test('default local model resolves without a manual pick, like the provider page', () async {
    final seen = <String>[];
    final eligible = await resolveOfflineChatEligibility(
      localFork: true,
      apiBaseUrl: 'http://127.0.0.1:8000/',
      api: _api(settings: _settings(), active: {
        'llm': ['local-llm']
      }),
      isModelDownloaded: (id) async {
        seen.add(id);
        return true;
      },
    );
    expect(eligible, isTrue);
    expect(seen, ['edge-llama-qwen3.5-0.8b-q4_k_m']);
  });

  test('a stale manual model id falls back to the default, a valid pick is kept', () async {
    final seen = <String>[];
    Future<bool> probe(Map<String, String> selected) => resolveOfflineChatEligibility(
          localFork: true,
          apiBaseUrl: 'http://127.0.0.1:8000/',
          api: _api(settings: _settings(selected: selected), active: {
            'llm': ['local-llm']
          }),
          isModelDownloaded: (id) async {
            seen.add(id);
            return true;
          },
        );

    expect(await probe({'llm': 'stale-id'}), isTrue);
    expect(await probe({'llm': 'cactus-qwen3.5-0.8b-int4'}), isTrue);
    expect(seen, [
      'edge-llama-qwen3.5-0.8b-q4_k_m',
      'cactus-qwen3.5-0.8b-int4',
    ]);
  });

  test('a cloud route stays ineligible even with local backend and downloaded model', () async {
    final eligible = await resolveOfflineChatEligibility(
      localFork: true,
      apiBaseUrl: 'http://127.0.0.1:8000/',
      api: _api(
        settings: _settings(primary: 'minimax'),
        active: {
          'llm': ['minimax', 'local-llm']
        },
      ),
      isModelDownloaded: (_) async => true,
    );
    expect(eligible, isFalse);
  });

  test('a remote configured service cannot unlock offline chat', () async {
    final calls = <String>[];
    final eligible = await resolveOfflineChatEligibility(
      localFork: true,
      apiBaseUrl: 'https://api.omiapi.com/',
      api: _api(
        settings: _settings(),
        active: {
          'llm': ['local-llm']
        },
        onCall: calls.add,
      ),
      isModelDownloaded: (_) async => true,
    );
    expect(eligible, isFalse);
    expect(calls, isEmpty, reason: 'a remote service must not even be consulted for offline chat');
  });

  test('an unreachable or failing local backend fails closed', () async {
    expect(
      await resolveOfflineChatEligibility(
        localFork: true,
        apiBaseUrl: 'http://127.0.0.1:9/',
        isModelDownloaded: (_) async => true,
      ),
      isFalse,
    );
    final failing = ProviderApi(send: (_, __, ___) async => throw http.ClientException('down'));
    expect(
      await resolveOfflineChatEligibility(
        localFork: true,
        apiBaseUrl: 'http://127.0.0.1:8000/',
        api: failing,
        isModelDownloaded: (_) async => true,
      ),
      isFalse,
    );
  });

  test('a missing downloaded model fails closed', () async {
    final eligible = await resolveOfflineChatEligibility(
      localFork: true,
      apiBaseUrl: 'http://127.0.0.1:8000/',
      api: _api(settings: _settings(), active: {
        'llm': ['local-llm']
      }),
      isModelDownloaded: (_) async => false,
    );
    expect(eligible, isFalse);
  });
}
