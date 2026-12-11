import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/local_backend/model_bootstrap.dart';

ProviderChannel _channel(String id, {required bool requiresModel, List<String> caps = const []}) =>
    ProviderChannel(id: id, label: id, capabilities: caps, staticModels: const {}, requiresModel: requiresModel);

ProviderAccount _account(String id) => ProviderAccount(id: id);

void main() {
  test('collects routed local model channels plus voice/wake models', () {
    final catalog = [
      _channel('local-whisper', requiresModel: true, caps: ['asr']),
      _channel('local-tts', requiresModel: false, caps: ['tts']),
      _channel('local-llm', requiresModel: true, caps: ['llm']),
      _channel('local-diar', requiresModel: true),
      _channel('local-kws', requiresModel: true),
      _channel('minimax', requiresModel: false, caps: ['asr']),
    ];
    final settings = ProviderSettings(
      version: 1,
      accounts: [_account('local-whisper'), _account('local-tts'), _account('local-llm')],
      routing: const {
        'asr': RouteChain(primary: 'local-whisper'),
        'tts': RouteChain(primary: 'local-tts'),
        'llm': RouteChain(primary: 'minimax'),
      },
    );
    final pending = requiredModelChannels(
      settings: settings,
      catalog: catalog,
      ready: const {},
      includeVoiceWake: true,
    );
    expect(pending, {'local-whisper', 'local-diar', 'local-kws'});
  });

  test('skips ready models and unselected cards', () {
    final catalog = [
      _channel('local-whisper', requiresModel: true, caps: ['asr']),
      _channel('local-sensevoice', requiresModel: true, caps: ['asr']),
      _channel('local-diar', requiresModel: true),
      _channel('local-kws', requiresModel: true),
    ];
    final settings = ProviderSettings(
      version: 1,
      accounts: [_account('local-sensevoice')],
      routing: const {'asr': RouteChain(primary: 'local-sensevoice')},
    );
    final pending = requiredModelChannels(
      settings: settings,
      catalog: catalog,
      ready: const {'local-sensevoice'},
      includeVoiceWake: false,
    );
    expect(pending, isEmpty);
  });

  test('routed embed models are downloaded (B7 D-B7-3)', () {
    final catalog = [
      _channel('local-embed', requiresModel: true, caps: ['embed']),
      _channel('local-whisper', requiresModel: true, caps: ['asr']),
    ];
    final settings = ProviderSettings(
      version: 1,
      accounts: [_account('local-embed'), _account('local-whisper')],
      routing: const {
        'embed': RouteChain(primary: 'local-embed'),
        'asr': RouteChain(primary: 'local-whisper'),
      },
    );
    final pending = requiredModelChannels(
      settings: settings,
      catalog: catalog,
      ready: const {},
      includeVoiceWake: false,
    );
    // local-embed must be in the download queue; before the fix the loop only
    // looked at asr/tts/llm/realtime, so a routed embed was never downloaded.
    expect(pending, contains('local-embed'));
    expect(pending, contains('local-whisper'));
  });

  test('fresh install (SenseVoice-first ASR) downloads SenseVoice, not whisper', () {
    // Owner decision 2026-12-08: the backend's default ASR chain leads with
    // local-sensevoice, so the onboarding/settings bootstrap must fetch the
    // SenseVoice model (~240 MB) on a fresh install.
    final catalog = [
      _channel('local-sensevoice', requiresModel: true, caps: ['asr']),
      _channel('local-whisper', requiresModel: true, caps: ['asr']),
      _channel('local-stt', requiresModel: false, caps: ['asr']),
    ];
    final settings = ProviderSettings(
      version: 1,
      accounts: [_account('local-sensevoice'), _account('local-whisper')],
      routing: const {
        'asr': RouteChain(primary: 'local-sensevoice', fallbacks: ['local-whisper', 'local-stt']),
      },
    );
    final pending = requiredModelChannels(
      settings: settings,
      catalog: catalog,
      ready: const {},
      includeVoiceWake: false,
    );
    expect(pending, contains('local-sensevoice'));
    // local-stt is key-free (no model), so it is never a download.
    expect(pending, isNot(contains('local-stt')));
  });
}
