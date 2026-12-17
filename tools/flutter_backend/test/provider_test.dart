import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/embed_client.dart';
import 'package:flutter_backend/src/llm_client.dart';
import 'package:flutter_backend/src/provider_catalog.dart';
import 'package:flutter_backend/src/provider_router.dart';
import 'package:flutter_backend/src/provider_settings.dart';
import 'package:flutter_backend/src/provider_surfaces.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:flutter_backend/src/stt_client.dart';
import 'package:flutter_backend/src/tts.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  group('catalog', () {
    test('local channels are key-free and first in the list', () {
      final ids = kProviderCatalog.map((d) => d.id).toList();
      expect(ids.take(4), ['local-stt', 'local-whisper', 'local-sensevoice', 'local-asr-system']);
      for (final id in ids.take(4)) {
        expect(descriptorOf(id)!.requiresKey, isFalse);
      }
    });

    test('on-device model channels activate only after the model is reported', () async {
      final db = LocalDb.inMemory();
      await db.migrate();
      addTearDown(db.close);
      final keys = ProviderKeyStore(db);
      expect(keys.activated('local-whisper'), isFalse, reason: 'no model row yet');
      keys.setModelState('local-whisper', model: 'tiny', sizeBytes: 77691713);
      expect(keys.activated('local-whisper'), isTrue);
      expect(keys.modelState('local-whisper')!['model'], 'tiny');
      keys.clearModelState('local-whisper');
      expect(keys.activated('local-whisper'), isFalse);
      // Plain local cards stay key-and-model free.
      expect(keys.activated('local-stt'), isTrue);
    });

    test('every capability a card declares has a static model entry', () {
      for (final d in kProviderCatalog) {
        if (d.id == 'custom') continue;
        for (final cap in d.capabilities) {
          expect(
            d.staticModels.containsKey(cap.name),
            isTrue,
            reason: '${d.id} declares ${cap.name} without a static list',
          );
        }
      }
    });
  });

  group('sortModels newest-first', () {
    test('stable releases beat previews and newer majors win', () {
      final sorted = sortModels(['model-1.0', 'model-2.0', 'model-2.0-preview', 'model-10.0']);
      expect(sorted.first, 'model-10.0');
      expect(sorted.contains('model-2.0-preview'), isFalse, reason: 'previews drop when a stable exists');
    });

    test('static order breaks ties when versions match', () {
      final sorted = sortModels(['b-same', 'a-same'], staticOrder: ['b-same', 'a-same']);
      expect(sorted, ['b-same', 'a-same']);
    });
  });

  group('settings round-trip', () {
    test('defaults: system recognizer ASR primary, SenseVoice then whisper, domestic free-tier LLM', () {
      final s = ProviderSettings.defaults();
      // 2026-12-09: the phone's own recognizer leads (no download, falls through
      // on a host without one); the local models follow (SenseVoice default
      // 2026-12-08, whisper fallback), then the cloud cards.
      expect(s.routing.asr.primary, 'local-asr-system');
      expect(s.routing.asr.chain.take(3), ['local-asr-system', 'local-sensevoice', 'local-whisper']);
      expect(s.routing.asr.chain, contains('local-stt'));
      expect(s.routing.tts.primary, 'local-tts');
      // TTS is local only by default: the system voice, then Melo. A cloud voice is never default.
      expect(s.routing.tts.chain, ['local-tts', 'local-tts-sherpa']);
      expect(s.routing.tts.chain, isNot(contains('unisound')));
      expect(s.routing.tts.chain, isNot(contains('edge')));
      // On-device LLM is opt-in; cloud cards are the default chat path.
      expect(s.routing.llm.primary, isEmpty);
      expect(s.routing.llm.chain, isNot(contains('local-llm')));
      expect(s.routing.realtime.primary, isEmpty);
      // Domestic providers sit ahead of everything else in the fallback
      // chains: a key-less card is skipped, the first key the user fills
      // becomes the working route.
      expect(s.routing.llm.fallbacks, ['modelscope', 'siliconflow', 'unisound', 'xfyun']);
      expect(s.routing.asr.chain, containsAll(['siliconflow', 'unisound']));
      expect(s.routing.embed!.primary, 'local-embed');
      expect(s.routing.embed!.fallbacks, ['siliconflow']);
    });

    test('defaults keep the on-device LLM opt-in', () {
      final s = ProviderSettings.defaults();
      expect(s.routing.llm.primary, isEmpty);
      expect(s.routing.llm.chain, isNot(contains('local-llm')));
      expect(s.routing.llm.fallbacks, ['modelscope', 'siliconflow', 'unisound', 'xfyun']);
    });

    test('encode/decode preserves cards, selection and routes', () {
      final s = ProviderSettings.defaults()
          .withAccount(ProviderAccount(id: 'minimax', selectedModels: {'llm': 'MiniMax-M3.1-Flash'}))
          .copyWith(
            routing: ProviderRouting(
              asr: RouteChain(primary: 'local-stt', fallbacks: ['siliconflow']),
              tts: RouteChain(primary: 'local-tts'),
              realtime: RouteChain(primary: 'qwen'),
              llm: RouteChain(primary: 'minimax', fallbacks: ['siliconflow']),
            ),
          );
      final back = ProviderSettings.decode(s.encode());
      expect(back.account('minimax')!.selectedModels['llm'], 'MiniMax-M3.1-Flash');
      expect(back.routing.asr.primary, 'local-stt');
      expect(back.routing.asr.fallbacks, ['siliconflow']);
      expect(back.routing.llm.fallbacks, ['siliconflow']);
    });

    test('RouteChain drops the primary from its own fallbacks', () {
      final c = RouteChain(primary: 'a', fallbacks: ['a', 'b', 'b']);
      expect(c.fallbacks, ['b']);
      expect(c.chain, ['a', 'b']);
    });

    test('unknown version falls back to defaults', () {
      final back = ProviderSettings.decode('{"version": 99, "accounts": []}');
      expect(back.routing.llm.primary, isEmpty);
    });

    test('upgrade seeds a missing local-asr-system account without touching others (D-B6-1)', () {
      // The B6 phone settings after upgrade: ASR migrated to `local-asr-system`
      // (system-first chain) but the account list still holds only the old
      // key-free cards. `resolve()` skips an id with no account row, so the
      // system recognizer was never called and every entry fell to SenseVoice.
      final stored =
          '{'
          '"version":1,'
          '"accounts":['
          '{"id":"local-stt"},{"id":"local-whisper"},{"id":"local-sensevoice"},'
          '{"id":"local-tts"},{"id":"local-tts-sherpa"},{"id":"local-llm"},{"id":"edge"}'
          '],'
          '"routing":{'
          '"asr":{"primary":"local-asr-system","fallbacks":["local-sensevoice","local-whisper","local-stt","siliconflow","unisound"]},'
          '"tts":{"primary":"local-tts","fallbacks":["local-tts-sherpa"]},'
          '"realtime":{"primary":"","fallbacks":[]},'
          '"llm":{"primary":"","fallbacks":["modelscope","siliconflow","unisound","xfyun"]},'
          '"embed":{"primary":"local-embed","fallbacks":["siliconflow"]}'
          '}'
          '}';
      final decoded = ProviderSettings.decode(stored);

      // The missing key-free card is backfilled; the others keep their place.
      expect(decoded.accounts.map((a) => a.id), contains('local-asr-system'));
      expect(decoded.accounts, hasLength(8));
      expect(decoded.account('local-asr-system'), isNotNull);

      // The routing (already migrated) is preserved, not reset.
      expect(decoded.routing.asr.primary, 'local-asr-system');
      expect(decoded.routing.tts.chain, ['local-tts', 'local-tts-sherpa']);
    });

    test('upgrade leaves an existing local-asr-system account alone', () {
      // A build backfilled it before, or a fresh file already has it: appended
      // nothing, however the user changed the rest.
      const stored =
          '{'
          '"version":1,'
          '"accounts":['
          '{"id":"local-stt"},{"id":"local-asr-system"},{"id":"edge"}'
          '],'
          '"routing":{'
          '"asr":{"primary":"local-asr-system","fallbacks":["local-sensevoice"]},'
          '"tts":{"primary":"local-tts","fallbacks":[]},'
          '"realtime":{"primary":"","fallbacks":[]},'
          '"llm":{"primary":"","fallbacks":[]},'
          '"embed":{"primary":"local-embed","fallbacks":["siliconflow"]}'
          '}'
          '}';
      final decoded = ProviderSettings.decode(stored);
      expect(decoded.accounts.map((a) => a.id), ['local-stt', 'local-asr-system', 'edge']);
    });

    test('an untouched legacy ASR chain migrates to the system-recognizer default', () {
      // A stored routing equal to an old default (either the 2026-12-08
      // SenseVoice-first chain or the earlier local-stt chain) means the reader
      // never changed ASR: move it to the current default.
      const legacySenseVoice =
          '{"version":1,"accounts":[],"routing":{'
          '"asr":{"primary":"local-sensevoice","fallbacks":["local-whisper","local-stt","siliconflow","unisound"]},'
          '"tts":{"primary":"local-tts","fallbacks":[]},'
          '"realtime":{"primary":"","fallbacks":[]},'
          '"llm":{"primary":"","fallbacks":[]}}}';
      expect(ProviderSettings.decode(legacySenseVoice).routing.asr.primary, 'local-asr-system');
      // The pre-2026-12-08 default (local-stt + the two cloud fallbacks).
      const legacy =
          '{"version":1,"accounts":[],"routing":{'
          '"asr":{"primary":"local-stt","fallbacks":["siliconflow","unisound"]},'
          '"tts":{"primary":"local-tts","fallbacks":[]},'
          '"realtime":{"primary":"","fallbacks":[]},'
          '"llm":{"primary":"","fallbacks":[]}}}';
      final migrated = ProviderSettings.decode(legacy);
      expect(migrated.routing.asr.primary, 'local-asr-system');
    });

    test('an explicit ASR choice is preserved on upgrade', () {
      // Any chain that is not the legacy default is a reader's own pick.
      const explicit =
          '{"version":1,"accounts":[],"routing":{'
          '"asr":{"primary":"siliconflow","fallbacks":["unisound"]},'
          '"tts":{"primary":"local-tts","fallbacks":[]},'
          '"realtime":{"primary":"","fallbacks":[]},'
          '"llm":{"primary":"","fallbacks":[]}}}';
      final kept = ProviderSettings.decode(explicit);
      expect(kept.routing.asr.primary, 'siliconflow');
      expect(kept.routing.asr.fallbacks, ['unisound']);
    });

    test('an untouched legacy TTS chain (with a cloud fallback) migrates off the cloud voice', () {
      // The pre-2026-12-09 stored default put `unisound` after the local voices.
      const legacy =
          '{"version":1,"accounts":[],"routing":{'
          '"asr":{"primary":"local-sensevoice","fallbacks":["local-whisper","local-stt","siliconflow","unisound"]},'
          '"tts":{"primary":"local-tts","fallbacks":["local-tts-sherpa","unisound"]},'
          '"realtime":{"primary":"","fallbacks":[]},'
          '"llm":{"primary":"","fallbacks":[]}}}';
      final migrated = ProviderSettings.decode(legacy);
      expect(migrated.routing.tts.chain, ['local-tts', 'local-tts-sherpa']);
      expect(migrated.routing.tts.chain, isNot(contains('unisound')));
    });

    test('an explicit TTS choice (including the cloud card as primary) is preserved on upgrade', () {
      const explicit =
          '{"version":1,"accounts":[],"routing":{'
          '"asr":{"primary":"local-sensevoice","fallbacks":["local-whisper","local-stt","siliconflow","unisound"]},'
          '"tts":{"primary":"edge","fallbacks":["local-tts"]},'
          '"realtime":{"primary":"","fallbacks":[]},'
          '"llm":{"primary":"","fallbacks":[]}}}';
      final kept = ProviderSettings.decode(explicit);
      // A reader who made a cloud voice the primary keeps it; only untouched defaults move.
      expect(kept.routing.tts.primary, 'edge');
      expect(kept.routing.tts.chain, ['edge', 'local-tts']);
    });

    test('an untouched TTS default migrates while a separate explicit ASR choice stays', () {
      const mixed =
          '{"version":1,"accounts":[],"routing":{'
          '"asr":{"primary":"siliconflow","fallbacks":["unisound"]},'
          '"tts":{"primary":"local-tts","fallbacks":["local-tts-sherpa","unisound"]},'
          '"realtime":{"primary":"","fallbacks":[]},'
          '"llm":{"primary":"","fallbacks":[]}}}';
      final kept = ProviderSettings.decode(mixed);
      expect(kept.routing.asr.primary, 'siliconflow', reason: 'an explicit ASR pick is untouched');
      expect(kept.routing.tts.chain, [
        'local-tts',
        'local-tts-sherpa',
      ], reason: 'an untouched TTS default loses the cloud fallback');
    });
  });

  group('router resolution', () {
    late LocalDb db;
    late ProviderRouter router;

    setUp(() async {
      db = LocalDb.inMemory();
      await db.migrate();
      router = ProviderRouter(db);
    });

    tearDown(() => db.close());

    test('fresh install activates exactly the key-free channels', () {
      // local-llm needs its model downloaded first: chat stays cloud-only
      // until a key is added or the model lands. local-asr-system is key-free
      // with requiresModel=false, so it activates everywhere; on a host
      // without a recognizer the call throws and the chain moves on.
      expect(router.activatedFor(ProviderCapability.llm), isEmpty);
      expect(router.activatedFor(ProviderCapability.vision), isEmpty);
      expect(router.activatedFor(ProviderCapability.asr), ['local-stt', 'local-asr-system']);
      expect(router.activatedFor(ProviderCapability.tts), ['local-tts', 'edge']);
      expect(router.activatedFor(ProviderCapability.realtime), isEmpty);
    });

    test('adding a key activates a cloud card in the unified picker', () {
      router.save(router.settings.withAccount(ProviderAccount(id: 'siliconflow')));
      expect(router.activatedFor(ProviderCapability.asr), ['local-stt', 'local-asr-system']);
      router.keys.setKey('siliconflow', 'sk-test');
      expect(
        router.activatedFor(ProviderCapability.asr),
        containsAll(['local-stt', 'local-asr-system', 'siliconflow']),
      );
    });

    test('unset llm_timeout_ms falls back to a default cap instead of no timeout', () {
      // D-B11-3: with no `llm_timeout_ms` setting the chain used to wait on a
      // hung upstream forever. The default must be non-null (fail closed) while
      // an explicit <=0 still opts out.
      expect(db.getSetting('llm_timeout_ms'), isNull);
      expect(router.llmTimeout, const Duration(seconds: 90));
    });

    test('explicit llm_timeout_ms overrides the default and <=0 means no timeout', () {
      db.setSetting('llm_timeout_ms', '5000');
      expect(router.llmTimeout, const Duration(milliseconds: 5000));
      db.setSetting('llm_timeout_ms', '0');
      expect(router.llmTimeout, isNull);
    });

    test('resolve follows primary then fallbacks and skips unactivated', () {
      router.save(
        router.settings
            .withAccount(ProviderAccount(id: 'siliconflow'))
            .copyWith(
              routing: ProviderRouting(
                asr: RouteChain(primary: 'local-stt', fallbacks: ['siliconflow']),
                tts: RouteChain(primary: 'local-tts'),
                realtime: RouteChain(),
                llm: RouteChain(primary: 'local-llm'),
              ),
            ),
      );
      expect(router.resolve(ProviderCapability.asr).map((c) => c.id), ['local-stt']);
      router.keys.setKey('siliconflow', 'sk-test');
      expect(router.resolve(ProviderCapability.asr).map((c) => c.id), ['local-stt', 'siliconflow']);
    });

    test('card default model is the newest static entry', () {
      router.save(router.settings.withAccount(ProviderAccount(id: 'siliconflow')));
      final acct = router.settings.account('siliconflow')!;
      final newest = acct.candidates(ProviderCapability.asr).first;
      // Newest by version, per the "default selects the latest" rule.
      expect(newest, 'XingChenAGI/XingChenASR-V3.2-Ultra');
      expect(acct.effectiveModel(ProviderCapability.asr), newest);
    });

    test('fresh install ranks the system recognizer first, then SenseVoice, then whisper', () {
      // 2026-12-09: the phone's own recognizer leads, the local models follow.
      // resolve() filters by activation, so assert the configured chain order.
      final chain = router.settings.routing.asr.chain;
      expect(chain.first, 'local-asr-system');
      expect(chain, containsAllInOrder(['local-sensevoice', 'local-whisper']));
      expect(chain.indexOf('local-sensevoice'), lessThan(chain.indexOf('local-stt')));
      expect(chain.indexOf('local-sensevoice'), lessThan(chain.indexOf('siliconflow')));
    });

    test('SenseVoice model missing but whisper downloaded: the chain uses whisper', () {
      // The fallback that keeps an already-working phone transcribing: with no
      // SenseVoice model row, local-sensevoice is inactive. The system card is
      // key-free so it still resolves first; the first *local model* is whisper.
      router.keys.setModelState('local-whisper', model: 'tiny', sizeBytes: 77691713);
      final ids = router.resolve(ProviderCapability.asr).map((c) => c.id).toList();
      expect(ids, isNot(contains('local-sensevoice')));
      expect(ids, contains('local-whisper'));
      expect(ids.firstWhere((id) => id != 'local-asr-system'), 'local-whisper');
    });
  });

  group('provider HTTP endpoints', () {
    late LocalDb db;
    late Handler handler;

    setUp(() async {
      db = LocalDb.inMemory();
      await db.migrate();
      handler = Api(db, providers: ProviderRouter(db, probeKeys: false)).handler;
    });

    tearDown(() => db.close());

    Future<Map<String, dynamic>> call(String method, String path, {Object? body}) async {
      final req = Request(
        method,
        Uri.parse('http://localhost$path'),
        body: body == null ? null : jsonEncode(body),
        headers: {'content-type': 'application/json'},
      );
      final res = await handler(req);
      final text = await res.readAsString();
      return {'status': res.statusCode, 'body': text.isEmpty ? null : jsonDecode(text)};
    }

    test('catalog lists local channels', () async {
      final r = await call('GET', '/v1/provider/catalog');
      expect(r['status'], 200);
      final ids = (r['body']['channels'] as List).map((c) => c['id']).toList();
      expect(ids, containsAll(['local-stt', 'local-sensevoice', 'local-tts', 'local-llm']));
    });

    test('standalone backend keeps the local-tts speaches label', () async {
      final r = await call('GET', '/v1/provider/catalog');
      final channel = (r['body']['channels'] as List).firstWhere((c) => c['id'] == 'local-tts') as Map;
      expect(channel['label'], '本地 TTS (speaches)');
    });

    test('embedded phone labels local-tts as the system voice', () async {
      // The embedded build injects the phone's system-engine surface for
      // local-tts; the card then shows 系统语音 (owner decision 2026-12-08).
      final phone = Api(db, providers: ProviderRouter(db, localTts: {'local-tts': _FakeTts()})).handler;
      final req = Request('GET', Uri.parse('http://localhost/v1/provider/catalog'));
      final res = await phone(req);
      final body = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      final channel = (body['channels'] as List).firstWhere((c) => c['id'] == 'local-tts') as Map;
      expect(channel['label'], '系统语音');
    });

    test('settings PUT round-trips and GET reflects it', () async {
      final put = await call(
        'PUT',
        '/v1/provider/settings',
        body: {
          'version': 1,
          'accounts': [
            {
              'id': 'minimax',
              'baseUrl': 'https://api.minimax.chat/v1',
              'selectedModels': {'llm': 'MiniMax-M3.1-Flash'},
            },
          ],
          'routing': {
            'asr': {'primary': 'local-stt', 'fallbacks': <String>[]},
            'tts': {'primary': 'local-tts', 'fallbacks': <String>[]},
            'realtime': {'primary': '', 'fallbacks': <String>[]},
            'llm': {'primary': 'minimax', 'fallbacks': <String>[]},
          },
        },
      );
      expect(put['status'], 200);
      final got = await call('GET', '/v1/provider/settings');
      expect(got['body']['routing']['llm']['primary'], 'minimax');
      expect(got['body']['accounts'][0]['id'], 'minimax');
    });

    test('active lists only activated channels per capability', () async {
      final r = await call('GET', '/v1/provider/active?capability=llm');
      expect(r['status'], 200);
      // local-llm still has no model row on a fresh install; cloud needs a
      // key. Nothing activated.
      expect(r['body']['llm'], isEmpty);
    });

    test('setting a key activates the channel without echoing it back', () async {
      final key = await call('PUT', '/v1/provider/key', body: {'id': 'siliconflow', 'key': 'sk-secret'});
      expect(key['status'], 200);
      expect(key['body']['activated'], isTrue);
      expect(jsonEncode(key['body']), isNot(contains('sk-secret')));
      final settings = await call('GET', '/v1/provider/settings');
      expect(jsonEncode(settings['body']), isNot(contains('sk-secret')));
    });
  });

  group('on-device surfaces', () {
    late LocalDb db;

    setUp(() async {
      db = LocalDb.inMemory();
      await db.migrate();
    });

    tearDown(() => db.close());

    test('embed route: on-device surface for local, cloud client for siliconflow', () async {
      final router = ProviderRouter(db, localEmbed: _FakeEmbed());
      // local-embed activates once its model row exists.
      router.keys.setModelState('local-embed', model: 'bge-base-zh-v1.5', sizeBytes: 102517333);
      final vectors = await router.embedSurface().embed(['你好', 'hello']);
      expect(vectors.length, 2);
      expect(vectors.first, [1.0, 2.0]);

      // Without the model row the chain skips local and uses the keyed cloud
      // card (siliconflow default fallback) — an EmbedException here because
      // the fake upstream does not exist; proving the chain moved past local.
      router.keys.clearModelState('local-embed');
      router.keys.setKey('siliconflow', 'sk-test');
      try {
        await router.embedSurface().embed(['hi']);
        fail('expected EmbedException from the unreachable cloud upstream');
      } on EmbedException catch (e) {
        expect(e.toString(), contains('no usable embed channel'));
      }
    });

    test('sttSurfaceNoSystem skips the system card; sttSurface keeps it first', () async {
      // Whole-clip routes (voice message, batch, on-device runner) use
      // sttSurface → system recognizer first. The live window uses
      // sttSurfaceNoSystem → the system card is skipped, the local model serves.
      final systemCalls = <List<Object?>>[];
      final whisperCalls = <List<Object?>>[];
      final router = ProviderRouter(
        db,
        localStt: {'local-asr-system': _FakeStt(systemCalls), 'local-whisper': _FakeStt(whisperCalls)},
      );
      router.keys.setModelState('local-whisper', model: 'tiny', sizeBytes: 1);

      final whole = await router.sttSurface().transcribePcm(Uint8List.fromList([1, 2]), sampleRate: 16000);
      expect(whole.text, 'fake transcription');
      expect(systemCalls, hasLength(1), reason: 'whole clip tries the system recognizer first');
      expect(whisperCalls, isEmpty);

      final live = await router.sttSurfaceNoSystem().transcribePcm(Uint8List.fromList([3, 4]), sampleRate: 16000);
      expect(live.text, 'fake transcription');
      expect(systemCalls, hasLength(1), reason: 'live window never calls the system recognizer');
      expect(whisperCalls, hasLength(1));
    });

    test('a silent system recognizer falls through to the local model (D-B12-2 甲)', () async {
      // The phone's system recognizer answered a clipped clip with no words and
      // no error; the transcript was then dropped as "转写为空". It must now be
      // treated like a failed hop: the local model is tried next.
      final silence = _FakeStt([])..text = '';
      final whisperCalls = <List<Object?>>[];
      final router = ProviderRouter(
        db,
        localStt: {'local-asr-system': silence, 'local-whisper': _FakeStt(whisperCalls)},
      );
      router.keys.setModelState('local-whisper', model: 'tiny', sizeBytes: 1);

      final whole = await router.sttSurface().transcribePcm(Uint8List.fromList([1, 2]), sampleRate: 16000);
      expect(whole.text, 'fake transcription', reason: 'the local model answered after the system silence');
      expect(whisperCalls, hasLength(1), reason: 'silence is not accepted as the final answer');
    });

    test('all-empty chain returns the empty answer, never throws (D-B12-2 甲)', () async {
      // When every recognizer answers nothing, the empty result is returned so
      // the locked "转写为空" drop rule (empty_text) still runs unchanged.
      final empty = _FakeStt([])..text = '';
      final router = ProviderRouter(db, localStt: {'local-asr-system': empty});
      final result = await router.sttSurface().transcribePcm(Uint8List.fromList([1, 2]), sampleRate: 16000);
      expect(result.text, '', reason: 'an all-empty chain answers empty, not an error');
    });

    test('an empty system reply never dials a cloud card (D-B12-2 甲)', () async {
      // Reaching siliconflow/unisound stays reserved for errors; an empty system
      // reply must fall to the local models but not open a cloud connection.
      final emptySystem = _FakeStt([])..text = '';
      final sensevoice = _FakeStt([])..text = 's';
      final router = ProviderRouter(db, localStt: {'local-asr-system': emptySystem, 'local-sensevoice': sensevoice});
      router.keys.setModelState('local-sensevoice', model: 'int8', sizeBytes: 239);
      router.save(
        router.settings.copyWith(
          routing: ProviderRouting(
            asr: RouteChain(primary: 'local-asr-system', fallbacks: ['local-sensevoice', 'siliconflow']),
            tts: RouteChain(primary: 'local-tts'),
            realtime: RouteChain(),
            llm: RouteChain(),
          ),
        ),
      );
      final result = await router.sttSurface().transcribePcm(Uint8List.fromList([9, 9]), sampleRate: 16000);
      expect(result.text, 's', reason: 'the local model served; no cloud hop happened');
    });

    test('local-stt card routes to the injected in-process surface, not HTTP', () async {
      final calls = <List<Object?>>[];
      final router = ProviderRouter(db, localStt: {'local-stt': _FakeStt(calls)});
      final result = await router.sttSurface().transcribePcm(
        Uint8List.fromList([1, 2, 3, 4]),
        sampleRate: 16000,
        channels: 1,
        language: 'zh',
      );
      expect(result.text, 'fake transcription');
      // The fake received the exact call parameters and never dialed a socket.
      expect(calls, [
        [16000, 1, 'zh'],
      ]);
    });

    test('per-card surfaces: sensevoice card gets its own engine', () async {
      final calls = <List<Object?>>[];
      final router = ProviderRouter(db, localStt: {'local-sensevoice': _FakeStt(calls)});
      // Mark the model downloaded so the card activates, then route asr to it.
      router.keys.setModelState('local-sensevoice', model: 'int8', sizeBytes: 239);
      router.save(
        router.settings.copyWith(
          routing: ProviderRouting(
            asr: RouteChain(primary: 'local-sensevoice'),
            tts: RouteChain(primary: 'local-tts'),
            realtime: RouteChain(),
            llm: RouteChain(),
          ),
        ),
      );
      final result = await router.sttSurface().transcribePcm(Uint8List.fromList([5, 6]), sampleRate: 16000);
      expect(result.text, 'fake transcription');
      expect(calls.single, [16000, 1, null]);
    });

    test('local-tts card routes to the injected in-process surface, not HTTP', () async {
      final router = ProviderRouter(db, localTts: {'local-tts': _FakeTts()});
      final audio = await router.ttsSurface().synthesize(TtsRequest('你好'));
      expect(audio, Uint8List.fromList([9, 9, 9]));
    });

    test('per-card TTS surfaces: the melo card gets its own engine and voiceId', () async {
      final router = ProviderRouter(
        db,
        localTts: {
          'local-tts': _FakeTts(),
          'local-tts-sherpa': _FakeTts(bytes: [7, 7]),
        },
      );
      router.keys.setModelState('local-tts-sherpa', model: 'vits-melo-tts-zh_en-int8', sizeBytes: 1);
      router.save(
        router.settings.copyWith(
          routing: ProviderRouting(
            asr: RouteChain(primary: 'local-stt'),
            tts: RouteChain(primary: 'local-tts-sherpa'),
            realtime: RouteChain(),
            llm: RouteChain(),
          ),
        ),
      );
      final audio = await router.ttsSurface().synthesize(TtsRequest('你好', voiceId: '2'));
      // The caller's voice id reaches the neural surface (speaker id).
      expect(audio, Uint8List.fromList([7, 7]));
      expect(_FakeTts.lastSeen?.voiceId, '2');
    });

    test('a TTS card without an injected surface falls through to the next channel', () async {
      // Only the system engine is injected; the melo card is "active" but
      // has no surface, so the chain moves on to it.
      final router = ProviderRouter(db, localTts: {'local-tts': _FakeTts()});
      router.keys.setModelState('local-tts-sherpa', model: 'vits-melo-tts-zh_en-int8', sizeBytes: 1);
      router.save(
        router.settings.copyWith(
          routing: ProviderRouting(
            asr: RouteChain(primary: 'local-stt'),
            tts: RouteChain(primary: 'local-tts-sherpa', fallbacks: ['local-tts']),
            realtime: RouteChain(),
            llm: RouteChain(),
          ),
        ),
      );
      final audio = await router.ttsSurface().synthesize(TtsRequest('你好'));
      expect(audio, Uint8List.fromList([9, 9, 9]));
    });

    test('local-llm routes to the injected in-process surface', () async {
      final seen = <String>[];
      final router = ProviderRouter(db, localLlm: {'local-llm': _FakeLlm(onText: seen.add)});
      router.keys.setModelState('local-llm', model: 'edge-llama-qwen3.5-0.8b-q4_k_m', sizeBytes: 435159680);
      router.save(
        router.settings.copyWith(
          routing: ProviderRouting(
            asr: RouteChain(primary: 'local-stt'),
            tts: RouteChain(primary: 'local-tts'),
            realtime: RouteChain(),
            llm: RouteChain(primary: 'local-llm'),
          ),
        ),
      );
      final reply = await router.llmSurface().complete([
        {'role': 'user', 'content': '你好'},
      ]);
      expect(reply.content, 'fake llm reply');
      expect(seen, ['你好']);

      final deltas = await router.llmSurface().stream([
        {'role': 'user', 'content': '讲个故事'},
      ]).toList();
      expect(deltas.join(), '半答');
    });

    test('llm stream: error before first token falls back to the next channel', () async {
      final fallbacks = <String>[];
      final flaky = _FakeLlm(beforeFirstError: LlmException('primary exploded'));
      final ok = _FakeLlm();
      final router = ProviderRouter(
        db,
        localLlm: {'local-llm': flaky, 'custom': ok},
        onFallback: (from, to, error) => fallbacks.add('$from->$to:$error'),
      );
      router.keys.setModelState('local-llm', model: 'edge-llama-qwen3.5-0.8b-q4_k_m', sizeBytes: 1);
      router.keys.setKey('custom', 'sk-test');
      router.save(
        router.settings
            .withAccount(ProviderAccount(id: 'custom', baseUrl: 'http://in-process', capabilities: {'llm'}))
            .copyWith(
              routing: ProviderRouting(
                asr: RouteChain(primary: 'local-stt'),
                tts: RouteChain(primary: 'local-tts'),
                realtime: RouteChain(),
                llm: RouteChain(primary: 'local-llm', fallbacks: ['custom']),
              ),
            ),
      );
      final deltas = await router.llmSurface().stream([
        {'role': 'user', 'content': 'hi'},
      ]).toList();
      expect(deltas.join(), '半答');
      expect(flaky.streamCalls, 1);
      expect(ok.streamCalls, 1, reason: 'chain moved to the fallback channel');
      expect(fallbacks.single, startsWith('local-llm->custom:'));
    });

    test('llm stream: error after first token never replays on another channel', () async {
      final flaky = _FakeLlm(afterFirstError: LlmException('died mid-stream'));
      final ok = _FakeLlm();
      final router = ProviderRouter(db, localLlm: {'local-llm': flaky, 'custom': ok});
      router.keys.setModelState('local-llm', model: 'edge-llama-qwen3.5-0.8b-q4_k_m', sizeBytes: 1);
      router.keys.setKey('custom', 'sk-test');
      router.save(
        router.settings
            .withAccount(ProviderAccount(id: 'custom', baseUrl: 'http://in-process', capabilities: {'llm'}))
            .copyWith(
              routing: ProviderRouting(
                asr: RouteChain(primary: 'local-stt'),
                tts: RouteChain(primary: 'local-tts'),
                realtime: RouteChain(),
                llm: RouteChain(primary: 'local-llm', fallbacks: ['custom']),
              ),
            ),
      );
      final received = <String>[];
      try {
        await for (final delta in router.llmSurface().stream([
          {'role': 'user', 'content': 'hi'},
        ])) {
          received.add(delta);
        }
        fail('expected the stream to error after the first token');
      } on LlmException {
        // The mid-stream failure propagated instead of silently truncating.
      }
      // '半' was delivered, then the failure propagated — no duplicate
      // generation on the fallback channel.
      expect(received, ['半']);
      expect(ok.streamCalls, 0, reason: 'no replay on the next channel');
    });

    test('llm timeout moves the chain to the next channel', () async {
      db.setSetting('llm_timeout_ms', '20');
      final slow = _FakeLlm(delay: const Duration(seconds: 2));
      final ok = _FakeLlm();
      final router = ProviderRouter(db, localLlm: {'local-llm': slow, 'custom': ok});
      router.keys.setModelState('local-llm', model: 'edge-llama-qwen3.5-0.8b-q4_k_m', sizeBytes: 1);
      router.keys.setKey('custom', 'sk-test');
      router.save(
        router.settings
            .withAccount(ProviderAccount(id: 'custom', baseUrl: 'http://in-process', capabilities: {'llm'}))
            .copyWith(
              routing: ProviderRouting(
                asr: RouteChain(primary: 'local-stt'),
                tts: RouteChain(primary: 'local-tts'),
                realtime: RouteChain(),
                llm: RouteChain(primary: 'local-llm', fallbacks: ['custom']),
              ),
            ),
      );
      final reply = await router.llmSurface().complete([
        {'role': 'user', 'content': 'hi'},
      ]);
      expect(reply.content, 'fake llm reply');
      expect(ok.completeCalls, 1, reason: 'slow primary timed out, chain moved on');
    });

    test('without injected surfaces the cards keep the HTTP chain', () {
      final router = ProviderRouter(db);
      expect(router.localStt, isEmpty);
      expect(router.localLlm, isEmpty);
      expect(router.localTts, isEmpty);
      // Resolution itself is unchanged: the key-free local cards still come
      // first (the system recognizer, then the whisper surface for local-stt).
      expect(router.resolve(ProviderCapability.asr).first.id, 'local-asr-system');
      expect(router.resolve(ProviderCapability.tts).first.id, 'local-tts');
    });
  });
}

class _FakeStt implements SttSurface {
  _FakeStt(this.seen);
  final List<List<Object?>> seen;

  /// Transcript to answer; tests set it to `''` for a silent recognizer.
  String text = 'fake transcription';

  @override
  Future<SttResult> transcribePcm(Uint8List pcm16, {int sampleRate = 16000, int channels = 1, String? language}) async {
    seen.add([sampleRate, channels, language]);
    return SttResult(text: text, segments: const []);
  }

  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) async =>
      SttResult(text: 'fake multipart', segments: const []);
}

class _FakeTts implements TtsSurface {
  _FakeTts({this.bytes = const [9, 9, 9]});

  final List<int> bytes;

  /// Last request any fake received (per-card routing assertions).
  static TtsRequest? lastSeen;

  @override
  Future<Uint8List> synthesize(TtsRequest req) async {
    lastSeen = req;
    return Uint8List.fromList(bytes);
  }
}

class _FakeEmbed implements EmbedSurface {
  @override
  Future<List<List<double>>> embed(List<String> texts) async => [
    for (final _ in texts) [1.0, 2.0],
  ];
}

class _FakeLlm implements LlmSurface {
  _FakeLlm({this.beforeFirstError, this.afterFirstError, this.delay, this.onText});

  final Object? beforeFirstError;
  final Object? afterFirstError;
  final Duration? delay;
  final void Function(String prompt)? onText;

  int completeCalls = 0;
  int streamCalls = 0;

  @override
  Future<LlmReply> complete(List<Map<String, String>> messages, {String? model, double? temperature}) async {
    completeCalls++;
    onText?.call(messages.where((m) => m['role'] == 'user').first['content'] ?? '');
    if (delay != null) await Future<void>.delayed(delay!);
    return LlmReply(content: 'fake llm reply', model: model);
  }

  @override
  Stream<String> stream(List<Map<String, String>> messages, {String? model, double? temperature}) async* {
    streamCalls++;
    if (beforeFirstError != null) throw beforeFirstError!;
    yield '半';
    if (afterFirstError != null) throw afterFirstError!;
    yield '答';
  }
}
