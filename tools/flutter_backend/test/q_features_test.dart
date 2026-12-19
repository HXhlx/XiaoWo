import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_backend/src/conversation.dart';
import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/llm_client.dart';
import 'package:flutter_backend/src/provider_router.dart';
import 'package:flutter_backend/src/provider_surfaces.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:flutter_backend/src/semantic_index.dart';
import 'package:flutter_backend/src/store.dart';
import 'package:flutter_backend/src/user_store.dart';
import 'package:flutter_backend/src/voiceprints.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  late LocalDb db;
  late Handler handler;
  late _FakeEmbed embed;
  late _FakeLlm llm;
  late _FakeVoiceprint voiceprint;

  Future<Map<String, dynamic>> send(String method, String path, {Object? body}) async {
    final req = Request(
      method,
      Uri.parse('http://localhost$path'),
      body: body == null ? null : jsonEncode(body),
      headers: {'content-type': 'application/json'},
    );
    final res = await handler(req);
    final text = await res.readAsString();
    return {'status': res.statusCode, 'body': text.isEmpty ? null : _tryJson(text)};
  }

  Future<Map<String, dynamic>> get(String p) => send('GET', p);
  Future<Map<String, dynamic>> post(String p, {Object? body}) => send('POST', p, body: body);
  Future<Map<String, dynamic>> patch(String p, {Object? body}) => send('PATCH', p, body: body);
  Future<Map<String, dynamic>> del(String p) => send('DELETE', p);

  setUp(() async {
    db = LocalDb.inMemory();
    await db.migrate();
    embed = _FakeEmbed();
    embed.vectorsByText = {
      '电影': [1.0, 0.0],
      '星际': [1.0, 0.0],
      '一起去看星际穿越': [1.0, 0.0],
      '今天买了两张电影票': [0.96, 0.01],
      '周末做了红烧肉': [-0.9, 0.2],
    };
    llm = _FakeLlm();
    voiceprint = _FakeVoiceprint();
    // Activate the local-embed card so writes embed at index time (a real
    // device reports the bge model downloaded; the test fakes an engine).
    ProviderKeyStore(db).setModelState('local-embed', model: 'bge', sizeBytes: 1);
    handler = Api(
      db,
      providers: ProviderRouter(db, localEmbed: embed, localLlm: {'local-llm': llm}, localVoiceprint: voiceprint),
    ).handler;
  });

  tearDown(() => db.close());

  ConversationSemanticIndex indexStore() => ConversationSemanticIndex(db);
  VoiceprintStore voiceprints() => VoiceprintStore(db);

  List<Map<String, dynamic>> segmentsOf(String id) => [for (final s in ConversationStore(db).segments(id)) s.toJson()];

  // ---- 1. semantic conversation search ----

  group('semantic conversation search', () {
    test('keyword fallback covers title + transcript beyond the recent 50', () async {
      // No embed engine: use a handler whose local-embed card is not activated,
      // so search must fall back to keyword over the stored chunk text.
      ProviderKeyStore(db).clearModelState('local-embed');
      handler = Api(db).handler;
      for (var i = 0; i < 52; i++) {
        await post(
          '/v1/conversations/from-segments',
          body: {
            'client_session_id': 'c$i',
            'title': '对话 $i',
            'transcript_segments': [
              {'text': i == 51 ? '特别相关的句子' : '普通的句子', 'is_user': true, 'start': 0, 'end': 2},
            ],
          },
        );
      }
      final r = await post('/v1/conversations/search', body: {'query': '特别相关'});
      expect(r['status'], 200);
      final items = (r['body'] as Map)['items'] as List;
      expect(items, isNotEmpty);
      expect((items.first as Map)['id'], 'c51');
      // The wire envelope the app decoder requires.
      expect((r['body'] as Map).containsKey('current_page'), isTrue);
      expect((r['body'] as Map).containsKey('total_pages'), isTrue);
    });

    test('semantic ranking orders by cosine and carries a snippet', () async {
      final texts = ['一起去看星际穿越', '今天买了两张电影票', '周末做了红烧肉'];
      for (var i = 0; i < texts.length; i++) {
        await post(
          '/v1/conversations/from-segments',
          body: {
            'client_session_id': 'movie$i',
            'title': '对话$i',
            'transcript_segments': [
              {'text': texts[i], 'is_user': true, 'start': 0, 'end': 2},
            ],
          },
        );
      }
      final r = await post('/v1/conversations/search', body: {'query': '电影', 'per_page': 10});
      final items = (r['body'] as Map)['items'] as List;
      expect((items.first as Map)['id'], 'movie0');
      final slices = (items.first as Map)['match_snippets'] as List;
      expect((slices.first as Map)['text'], '一起去看星际穿越');
    });

    test('deleting a conversation removes its index', () async {
      await post(
        '/v1/conversations/from-segments',
        body: {
          'client_session_id': 'gone',
          'title': '要删的对话',
          'transcript_segments': [
            {'text': '里面有个秘密', 'is_user': true, 'start': 0, 'end': 2},
          ],
        },
      );
      expect(indexStore().chunkCount, greaterThan(0));
      await del('/v1/conversations/gone?cascade=true');
      expect(indexStore().chunkCount, 0);
      final r = await post('/v1/conversations/search', body: {'query': '秘密'});
      expect((r['body'] as Map)['items'] as List, isEmpty);
    });

    test('deleting a conversation clears every row that hangs off it', () async {
      // D-B7d-1: a delete removed conversations/transcript_segments/
      // conversation_chunks/conversation_audio, but the tablet kept an orphaned
      // speaker_cluster_voiceprints row pointing at a gone conversation (and
      // voice-matches could list a print whose capture no longer existed).
      // Deleting must drop the cluster prints and speech samples too. An
      // unrelated person and their print are untouched.
      await post(
        '/v1/conversations/from-segments',
        body: {
          'client_session_id': 'del-wal',
          'started_at': '2026-12-11T02:39:52.000Z',
          'finished_at': '2026-12-11T02:45:06.520Z',
          'audio_paths': ['/sdcard/Music/xw-test/audio_del_opus_fs320_16000_1_fs320_1796956777.100000.bin'],
          'transcript_segments': [
            {'text': '要被删的对话', 'is_user': false, 'start': 0, 'end': 30},
          ],
        },
      );
      final vp = VoiceprintStore(db);
      vp.saveClusterPrint('del-wal', 'SPEAKER_01', [1.0, 0.1], start: 0, end: 3, talkSeconds: 3);
      vp.saveVoiceprint('person-me', [1.0, 0.0]); // an unrelated person must survive
      vp.addSpeechSample('person-me', 'del-wal', 0, 2);
      expect(VoiceprintStore(db).voiceMatches('person-me'), isNotEmpty, reason: 'cluster print exists');

      await del('/v1/conversations/del-wal?cascade=true');

      expect(
        VoiceprintStore(db).voiceMatches('person-me'),
        isEmpty,
        reason: 'cluster print for the deleted conversation is gone',
      );
      expect(
        VoiceprintStore(db).speechSamples('person-me'),
        isEmpty,
        reason: 'speech sample for the deleted conversation is gone',
      );
      expect(VoiceprintStore(db).voiceprint('person-me'), isNotNull, reason: 'the person itself survives');
    });

    test('resumable backfill skips already-indexed, embeds the stale', () async {
      // Seed two conversations; force one stale by clearing its state only.
      for (final id in ['b1', 'b2']) {
        await post(
          '/v1/conversations/from-segments',
          body: {
            'client_session_id': id,
            'title': '标题-$id',
            'transcript_segments': [
              {'text': '内容 $id', 'is_user': true, 'start': 0, 'end': 2},
            ],
          },
        );
      }
      db.db.execute("DELETE FROM conversation_index_state WHERE conversation_id = 'b2'");
      final store = ConversationStore(db);
      // The signature a resweep would compute for every conversation, from the
      // full conversation (list() carries no transcript).
      final current = <String, String>{};
      for (final c in store.list()) {
        final full = store.get(c.id)!;
        current[c.id] = ConversationSemanticIndex.signatureOf(
          ConversationText(
            id: full.id,
            title: full.title ?? '',
            segments: [
              for (final s in full.transcript ?? const <TranscriptSegment>[])
                IndexedSegment(text: s.text, start: s.start, end: s.end, speaker: s.speaker),
            ],
          ),
        );
      }
      final staleBefore = indexStore().staleConversationIds(current);
      expect(staleBefore, contains('b2'));
      expect(staleBefore, isNot(contains('b1')), reason: 'b1 already indexed');
      // Running it "again" after processing b2 leaves nothing stale (resume).
      await indexStore().reindex(
        ConversationText(
          id: 'b2',
          title: '标题-b2',
          segments: [IndexedSegment(text: '内容 b2', start: 0, end: 2)],
        ),
        embed: embed,
      );
      expect(indexStore().staleConversationIds(current), isNot(contains('b2')));
      expect(store.get('b2'), isNotNull);
    });

    test('C5: a long fused segment splits into pieces so its topic owns a chunk', () {
      // B7c: one ASR segment fused "单车链条" + "装修/家具" into a single long
      // line. chunk() used to keep it whole (diluting the bge vector so a pure
      // 家具 conversation won); now an over-480-char segment splits, giving the
      // 单车链条-leading piece its own chunk/embedding.
      final fused =
          '时候链条总是卡住还会发出很响的嘎吱声上坡尤其明显师傅把链条换了一条新的还给上了油。'
          '${'我觉得新房装修电器家具厨房台面橱柜漏水都要重新弄一下合同清单列清楚。' * 20}';
      final chunks = ConversationSemanticIndex.chunk(
        ConversationText(
          id: 'fused',
          segments: [IndexedSegment(text: fused, start: 0, end: 60)],
        ),
      );
      final transcriptChunks = chunks.where((c) => c.kind == 'transcript').toList();
      expect(transcriptChunks.length, greaterThan(1), reason: 'the long segment is split');
      expect(
        transcriptChunks.first.text,
        contains('链条'),
        reason: 'the chain sentence survives in its own leading chunk',
      );
      // Every piece respects the char budget.
      for (final c in transcriptChunks) {
        expect(c.text.length, lessThanOrEqualTo(480));
      }
      // Spans are distributed within the segment's [0,60] window.
      expect(transcriptChunks.first.start, 0);
      expect(transcriptChunks.last.end, closeTo(60, 0.001));
    });

    Map<String, dynamic> firstSnippet(Map<String, dynamic> r) {
      final items = (r['body'] as Map)['items'] as List;
      expect(items, isNotEmpty);
      return (((items.first as Map)['match_snippets'] as List).first as Map).cast<String, dynamic>();
    }

    Future<void> seedTwoSentence({String id = 'two-sentences', String title = '两句合成验证'}) async {
      final r = await post(
        '/v1/conversations/from-segments',
        body: {
          'client_session_id': id,
          'title': title,
          'transcript_segments': [
            {'text': '青石桥边看柳树', 'is_user': false, 'start': 0.0, 'end': 7.84},
            {'text': '白塔顶上数星星', 'is_user': false, 'start': 7.84, 'end': 15.36},
          ],
        },
      );
      expect(r['status'], 200);
    }

    test('keyword snippet seeks to the matching sentence inside a fused 15s chunk', () async {
      ProviderKeyStore(db).clearModelState('local-embed');
      handler = Api(db).handler;
      await seedTwoSentence();

      final second = firstSnippet(await post('/v1/conversations/search', body: {'query': '白塔'}));
      expect(second['text'], '白塔顶上数星星');
      expect(second['start'], 7.84);
      expect(second['end'], 15.36);

      final first = firstSnippet(await post('/v1/conversations/search', body: {'query': '青石'}));
      expect(first['text'], '青石桥边看柳树');
      expect(first['start'], 0.0);
      expect(first['end'], 7.84);
    });

    test('semantic snippet seeks to the matching sentence inside a fused 15s chunk', () async {
      embed.vectorsByText = {
        '两句合成验证': [0.0, 1.0],
        '青石桥边看柳树 白塔顶上数星星': [1.0, 0.0],
        '白塔': [1.0, 0.0],
        '青石': [1.0, 0.0],
      };
      await seedTwoSentence();

      final second = firstSnippet(await post('/v1/conversations/search', body: {'query': '白塔'}));
      expect(second['text'], '白塔顶上数星星');
      expect(second['start'], 7.84);
      expect(second['end'], 15.36);

      final first = firstSnippet(await post('/v1/conversations/search', body: {'query': '青石'}));
      expect(first['text'], '青石桥边看柳树');
      expect(first['start'], 0.0);
      expect(first['end'], 7.84);
    });

    test('query trim and English case fold still return the original sentence and times', () async {
      ProviderKeyStore(db).clearModelState('local-embed');
      handler = Api(db).handler;
      await post(
        '/v1/conversations/from-segments',
        body: {
          'client_session_id': 'english-case',
          'title': 'English notes',
          'transcript_segments': [
            {'text': 'Walk to the park', 'is_user': false, 'start': 0.0, 'end': 2.0},
            {'text': 'Read the BOOK tonight', 'is_user': false, 'start': 2.0, 'end': 5.5},
          ],
        },
      );
      final slice = firstSnippet(await post('/v1/conversations/search', body: {'query': '  read the book  '}));
      expect(slice['text'], 'Read the BOOK tonight');
      expect(slice['start'], 2.0);
      expect(slice['end'], 5.5);
    });

    test('repeated word in one chunk picks the earliest real sentence', () async {
      ProviderKeyStore(db).clearModelState('local-embed');
      handler = Api(db).handler;
      await post(
        '/v1/conversations/from-segments',
        body: {
          'client_session_id': 'repeated',
          'title': '重复词',
          'transcript_segments': [
            {'text': '晨光里散步', 'is_user': false, 'start': 0.0, 'end': 3.0},
            {'text': '晨光里读书', 'is_user': false, 'start': 3.0, 'end': 6.0},
          ],
        },
      );
      final slice = firstSnippet(await post('/v1/conversations/search', body: {'query': '晨光'}));
      expect(slice['text'], '晨光里散步');
      expect(slice['start'], 0.0);
      expect(slice['end'], 3.0);
    });

    test('a single-sentence chunk keeps its existing snippet data', () async {
      ProviderKeyStore(db).clearModelState('local-embed');
      handler = Api(db).handler;
      await post(
        '/v1/conversations/from-segments',
        body: {
          'client_session_id': 'single',
          'transcript_segments': [
            {'text': '一起去看看新开的书店', 'is_user': false, 'start': 1.25, 'end': 4.75},
          ],
        },
      );
      final slice = firstSnippet(await post('/v1/conversations/search', body: {'query': '书店'}));
      expect(slice['text'], '一起去看看新开的书店');
      expect(slice['start'], 1.25);
      expect(slice['end'], 4.75);
    });

    test('cross-sentence query keeps the original fused chunk text and timing', () async {
      ProviderKeyStore(db).clearModelState('local-embed');
      handler = Api(db).handler;
      await seedTwoSentence(id: 'cross-sentence');
      final cross = firstSnippet(await post('/v1/conversations/search', body: {'query': '柳树 白塔'}));
      expect(cross['text'], '青石桥边看柳树 白塔顶上数星星');
      expect(cross['start'], 0.0);
      expect(cross['end'], 15.36);
    });

    test('semantic hit without a literal match keeps the original chunk snippet', () async {
      embed.vectorsByText = {
        '两句合成验证': [0.0, 1.0],
        '青石桥边看柳树 白塔顶上数星星': [1.0, 0.0],
        '晚风': [1.0, 0.0],
      };
      await seedTwoSentence(id: 'semantic-no-literal');
      final semantic = firstSnippet(await post('/v1/conversations/search', body: {'query': '晚风'}));
      expect(semantic['text'], '青石桥边看柳树 白塔顶上数星星');
      expect(semantic['start'], 0.0);
      expect(semantic['end'], 15.36);
    });

    test('title-only semantic hit has no timestamp and never invents one', () async {
      embed.vectorsByText = {
        '两句合成验证': [1.0, 0.0],
        '青石桥边看柳树 白塔顶上数星星': [0.0, 1.0],
        '合成': [1.0, 0.0],
      };
      await seedTwoSentence(id: 'title-only');
      final title = firstSnippet(await post('/v1/conversations/search', body: {'query': '合成'}));
      expect(title['text'], '两句合成验证');
      expect(title['start'], isNull);
      expect(title['end'], isNull);
    });

    test('split long sentence keeps its piece text and proportional timing', () async {
      ProviderKeyStore(db).clearModelState('local-embed');
      handler = Api(db).handler;
      final fused = '${'青石' * 300}白塔';
      await post(
        '/v1/conversations/from-segments',
        body: {
          'client_session_id': 'fused-sentence',
          'title': '长句',
          'transcript_segments': [
            {'text': fused, 'is_user': false, 'start': 0.0, 'end': 60.0},
          ],
        },
      );
      final tail = firstSnippet(await post('/v1/conversations/search', body: {'query': '白塔'}));
      expect(tail['text'], isNot(fused));
      expect(tail['text'] as String, contains('白塔'));
      expect((tail['start'] as num).toDouble(), greaterThan(0.0));
      expect((tail['end'] as num).toDouble(), closeTo(60.0, 0.001));
    });

    test('stale sentence moved outside the indexed block keeps chunk timing', () async {
      ProviderKeyStore(db).clearModelState('local-embed');
      handler = Api(db).handler;
      await seedTwoSentence(id: 'stale-outside');
      db.db.execute(
        'UPDATE transcript_segments SET start = ?, end = ? '
        "WHERE conversation_id = 'stale-outside' AND text = '白塔顶上数星星'",
        [30.0, 40.0],
      );
      final stale = firstSnippet(await post('/v1/conversations/search', body: {'query': '白塔'}));
      expect(stale['text'], '青石桥边看柳树 白塔顶上数星星');
      expect(stale['start'], 0.0);
      expect(stale['end'], 15.36);
    });

    test('zero-length target sentence keeps the original chunk text and timing', () async {
      ProviderKeyStore(db).clearModelState('local-embed');
      handler = Api(db).handler;
      await seedTwoSentence(id: 'zero-length-sentence');
      db.db.execute(
        'UPDATE transcript_segments SET start = ?, end = ? '
        "WHERE conversation_id = 'zero-length-sentence' AND text = '白塔顶上数星星'",
        [7.84, 7.84],
      );
      final slice = firstSnippet(await post('/v1/conversations/search', body: {'query': '白塔'}));
      expect(slice['text'], '青石桥边看柳树 白塔顶上数星星');
      expect(slice['start'], 0.0);
      expect(slice['end'], 15.36);
    });

    test('negative chunk timing keeps the original chunk snippet', () async {
      ProviderKeyStore(db).clearModelState('local-embed');
      handler = Api(db).handler;
      await seedTwoSentence(id: 'negative-chunk');
      db.db.execute(
        'UPDATE conversation_chunks SET start = ?, end = ? '
        "WHERE conversation_id = 'negative-chunk' AND kind = 'transcript'",
        [-5.0, 15.36],
      );
      final slice = firstSnippet(await post('/v1/conversations/search', body: {'query': '白塔'}));
      expect(slice['text'], '青石桥边看柳树 白塔顶上数星星');
      expect(slice['start'], -5.0);
      expect(slice['end'], 15.36);
    });

    test('reversed sentence timing keeps the original chunk snippet', () async {
      ProviderKeyStore(db).clearModelState('local-embed');
      handler = Api(db).handler;
      await seedTwoSentence(id: 'reversed-sentence');
      db.db.execute(
        'UPDATE transcript_segments SET start = ?, end = ? '
        "WHERE conversation_id = 'reversed-sentence' AND text = '白塔顶上数星星'",
        [15.36, 7.84],
      );
      final slice = firstSnippet(await post('/v1/conversations/search', body: {'query': '白塔'}));
      expect(slice['text'], '青石桥边看柳树 白塔顶上数星星');
      expect(slice['start'], 0.0);
      expect(slice['end'], 15.36);
    });

    test('same word in two blocks only matches the winning block sentence', () async {
      embed.vectorsByText = {
        '晨光里散步': [0.0, 1.0],
        '晨光里读书': [1.0, 0.0],
        '晨光': [1.0, 0.0],
      };
      await post(
        '/v1/conversations/from-segments',
        body: {
          'client_session_id': 'two-blocks',
          'transcript_segments': [
            {'text': '晨光里散步', 'is_user': false, 'start': 0.0, 'end': 2.0},
            {'text': '晨光里读书', 'is_user': false, 'start': 100.0, 'end': 102.0},
          ],
        },
      );
      final block = firstSnippet(await post('/v1/conversations/search', body: {'query': '晨光'}));
      expect(block['text'], '晨光里读书');
      expect(block['start'], 100.0);
      expect(block['end'], 102.0);
    });
  });

  group('agent-tool search', () {
    test('search_conversations ranks semantically; search-chunks returns a line', () async {
      embed.vectorsByText = {
        '电影': [1.0, 0.0],
        '星际': [1.0, 0.0],
        '一起去看星际穿越': [1.0, 0.0],
      };
      await post(
        '/v1/conversations/from-segments',
        body: {
          'client_session_id': 'a1',
          'title': '观影',
          'transcript_segments': [
            {'text': '一起去看星际穿越', 'is_user': true, 'start': 0, 'end': 2},
          ],
        },
      );
      final search = await post('/v1/tools/conversations/search', body: {'query': '电影'});
      expect((search['body'] as Map)['tool_name'], 'search_conversations');
      final chunks = await post('/v1/tools/conversations/search-chunks', body: {'query': '星际'});
      expect((chunks['body'] as Map)['result_text'] as String, contains('一起去看星际穿越'));
    });

    test('search_conversations finds an untitled conversation by its words', () async {
      // No title on the wire: the semantics must still reach it through the
      // transcript chunk (D-B7b-2), which the old title-only match could not.
      await post(
        '/v1/conversations/from-segments',
        body: {
          'client_session_id': 'untitled',
          'transcript_segments': [
            {'text': '我之前说过看牙医的事吗', 'is_user': false, 'start': 0, 'end': 2},
          ],
        },
      );
      final search = await post('/v1/tools/conversations/search', body: {'query': '看牙医'});
      final items = (search['body'] as Map)['result_text'] as String;
      expect(items, isNot(contains('没有找到相关对话')), reason: 'the untitled conversation is returned');
      expect(items, contains('1. '), reason: 'one row is listed');

      final chunks = await post('/v1/tools/conversations/search-chunks', body: {'query': '牙医'});
      expect((chunks['body'] as Map)['result_text'] as String, contains('看牙医'));
    });

    test('an old conversation stays searchable after the objectbox vector store is dropped (S1)', () async {
      // D-B11-1 / M8: an upgraded phone deletes its stale ObjectBox directory
      // and reopens an empty store. Conversation search must keep finding the
      // old conversation, because it never uses ObjectBox — it ranks
      // `conversation_chunks` in SQLite, and with that store gone the injected
      // index is null/empty so search falls back to keyword over the same rows.
      await post(
        '/v1/conversations/from-segments',
        body: {
          'client_session_id': 'old-conv',
          'transcript_segments': [
            {'text': '新房客厅很大采光也不错', 'is_user': false, 'start': 0, 'end': 2},
          ],
        },
      );
      // A handler with an explicit null vector index models the dropped store;
      // no local-embed engine is active, so the query path is keyword over SQLite.
      ProviderKeyStore(db).clearModelState('local-embed');
      final nullIndexHandler = Api(db, vectorIndex: null).handler;
      final req = Request(
        'POST',
        Uri.parse('http://localhost/v1/tools/conversations/search-chunks'),
        body: jsonEncode({'query': '客厅'}),
        headers: {'content-type': 'application/json'},
      );
      final res = await nullIndexHandler(req);
      final body = jsonDecode(await res.readAsString()) as Map;
      final text = body['result_text'] as String;
      expect(text, isNot(contains('没有找到')), reason: 'the old conversation is still found');
      expect(text, contains('客厅'));
    });

    test('action-items and daily-summaries search still answer', () async {
      await post(
        '/v1/action-items/batch',
        body: {
          'action_items': [
            {'description': '给妈妈打电话'},
            {'description': '买菜'},
          ],
        },
      );
      final a = await get('/v1/action-items/search?query=妈妈');
      expect((a['body'] as Map)['action_items'] as List, isNotEmpty);
      final d = await get('/v1/users/daily-summaries/search?query=x');
      expect((d['body'] as Map).containsKey('summaries'), isTrue);
    });
  });

  // ---- 2. speaker assignment + voiceprints ----

  group('speaker assignment', () {
    Future<String> seed(String id) async {
      await post(
        '/v1/conversations/from-segments',
        body: {
          'client_session_id': id,
          'title': '多人对话',
          'transcript_segments': [
            for (var i = 0; i < 4; i++)
              {'text': '第$i句', 'is_user': i.isEven, 'start': (i * 2).toDouble(), 'end': (i * 2 + 2).toDouble()},
          ],
        },
      );
      return id;
    }

    test('assign-bulk persists person on listed segments', () async {
      final id = await seed('sp1');
      // Segment ids are the DB rowids 1..4; assign ids 2,3 (indices 1,2).
      final r = await patch(
        '/v1/conversations/$id/segments/assign-bulk',
        body: {
          'segment_ids': ['2', '3'],
          'assign_type': 'person_id',
          'value': 'p-alice',
        },
      );
      expect(r['status'], 200);
      final segs = segmentsOf(id);
      expect(segs[1]['person_id'], 'p-alice');
      expect(segs[2]['person_id'], 'p-alice');
      expect(segs[0]['person_id'], isNull);
    });

    test('recording-speakers PATCH persists; GET returns identity + stream_speaker', () async {
      final id = await seed('sp2');
      final set = await patch(
        '/v1/conversations/$id/recording-speakers',
        body: {
          'person_id': 'p-bob',
          'is_user': false,
          'selections': [
            {
              'conversation_id': id,
              'segment_ids': ['2'],
              'speaker_id': 1,
            },
          ],
        },
      );
      expect((set['body'] as Map)['applied_count'], greaterThan(0));
      final got = await get('/v1/conversations/$id/recording-speakers');
      final segs = (((got['body'] as Map)['conversations'] as List).first as Map)['transcript_segments'] as List;
      expect((segs[1] as Map)['person_id'], 'p-bob');
      expect(((segs[1] as Map)['stream_speaker'] as String), startsWith('SPEAKER_'));
    });

    test('delete person clears segments, voiceprint and samples', () async {
      final id = await seed('sp3');
      await patch(
        '/v1/conversations/$id/segments/assign-bulk',
        body: {
          'segment_ids': ['2'],
          'assign_type': 'person_id',
          'value': 'p-dave',
        },
      );
      voiceprints().saveVoiceprint('p-dave', [0.9, 0.1]);
      voiceprints().addSpeechSample('p-dave', id, 0, 2);
      await del('/v1/users/people/p-dave');
      expect(segmentsOf(id)[1]['person_id'], isNull);
      expect(voiceprints().voiceprint('p-dave'), isNull);
      expect(voiceprints().speechSamples('p-dave'), isEmpty);
    });

    test('owner assignment keeps is_user and writes no person voiceprint', () async {
      final id = await seed('sp4');
      await patch(
        '/v1/conversations/$id/segments/assign-bulk',
        body: {
          'segment_ids': ['2'],
          'assign_type': 'is_user',
          'value': 'true',
        },
      );
      final segs = segmentsOf(id);
      expect(segs[1]['is_user'], isTrue);
      expect(segs[1]['person_id'], isNull);
      expect(voiceprints().allVoiceprints(), isEmpty, reason: 'owner is not a person voiceprint');
    });

    test('expired audio: assignment persists a name without a voiceprint', () async {
      final id = await seed('sp5');
      // No conversation_audio rows exist => nothing to learn from.
      final r = await patch(
        '/v1/conversations/$id/segments/assign-bulk',
        body: {
          'segment_ids': ['2'],
          'assign_type': 'person_id',
          'value': 'p-flo',
        },
      );
      expect(r['status'], 200);
      expect(segmentsOf(id)[1]['person_id'], 'p-flo');
      expect(voiceprints().voiceprint('p-flo'), isNull);
    });
  });

  group('voiceprint matching', () {
    test('three tiers: match / suggest / none', () {
      final store = VoiceprintStore(db);
      store.saveVoiceprint('a', [1.0, 0.0]);
      store.saveVoiceprint('b', [-1.0, 0.0]);
      final match = store.classify([1.0, 0.0], store.allVoiceprints());
      expect(match.tier, VoiceMatchTier.match);
      expect(match.personId, 'a');

      store.saveVoiceprint('near1', [0.75, 0.25]);
      store.saveVoiceprint('near2', [0.7, 0.3]);
      final suggest = store.classify([0.72, 0.28], store.allVoiceprints());
      expect(suggest.tier, VoiceMatchTier.suggest);

      final none = store.classify([0.0, 1.0], store.allVoiceprints());
      expect(none.tier, VoiceMatchTier.none);
    });

    test('correction/repeat merges via EMA and raises hits', () {
      final store = VoiceprintStore(db);
      store.saveVoiceprint('e', [1.0, 0.0]);
      store.mergeVoiceprint('e', [0.0, 1.0]);
      final v = store.voiceprint('e')!;
      expect(v[1], greaterThan(0.15));
      expect(store.hits('e'), 2);
    });

    test('voice-matches lists unnamed earlier speakers that sound like the person', () {
      final store = VoiceprintStore(db);
      store.saveVoiceprint('me', [1.0, 0.0]);
      store.saveClusterPrint('c-old', 'SPEAKER_01', [1.0, 0.1], start: 0, end: 3, talkSeconds: 3);
      final matches = store.voiceMatches('me');
      expect(matches, isNotEmpty);
      expect(matches.first.conversationId, 'c-old');
      expect(matches.first.speaker, 'SPEAKER_01');
    });

    test('speech samples list per slice and delete by index', () {
      final store = VoiceprintStore(db);
      store.addSpeechSample('p', 'c1', 0, 2);
      store.addSpeechSample('p', 'c1', 2, 5);
      expect(store.speechSamples('p').length, 2);
      expect(store.deleteSpeechSample('p', 0), isTrue);
      expect(store.speechSamples('p').length, 1);
    });
  });

  // ---- 3. daily summary ----

  group('daily summary', () {
    Future<void> seedDay(String id, String date) async {
      db.db.execute(
        'INSERT INTO conversations (id, started_at, title, finished_at, status, discarded) '
        'VALUES (?, ?, ?, ?, ?, 0)',
        [id, '${date}T10:00:00', '标题$id', '${date}T10:05:00', 'completed'],
      );
      db.db.execute('INSERT INTO transcript_segments (conversation_id, text, start, end, speaker) VALUES (?,?,?,?,?)', [
        id,
        '这是 $id 的转写',
        0,
        3,
        'SPEAKER_00',
      ]);
    }

    test('no LLM: valid wire shape from titles (highlights are objects)', () async {
      await seedDay('d1', '2026-11-25');
      final s = await UserStore(db).buildDailySummary('2026-11-25');
      expect(s['headline'], isNotEmpty);
      final h = (s['highlights'] as List).first as Map;
      expect(h['topic'], isNotEmpty);
      expect((h['conversation_ids'] as List).single, 'd1');
      expect(s['stats'], isA<Map>());
    });

    test('LLM fills fields', () async {
      await seedDay('d2', '2026-11-26');
      llm.reply = '{"headline":"今日主题","overview":"一段概述","highlights":[],"action_items":[{"description":"写报告","priority":"high"}],"decisions_made":[{"decision":"定了A"}],"knowledge_nuggets":[{"insight":"学到B"}],"unresolved_questions":[{"question":"C怎么做"}]}';
      final s = await UserStore(db, llm: llm).buildDailySummary('2026-11-26');
      expect(s['headline'], '今日主题');
      expect((s['action_items'] as List).first['description'], '写报告');
      expect((s['decisions_made'] as List).first['decision'], '定了A');
    });

    test('C7: a recap object inside prose + extra JSON still fills the fields', () async {
      // B7c: with an LLM card active the regenerated recap came back as the
      // titles fallback (overview "未命名对话；…", empty summaries,
      // summarized_conversations 0). The LLM reply was not ONE clean JSON
      // object — a translation-style model interleaves prose and more than one
      // `{…}`. The old first-{..last-} parse then failed and every field was
      // lost. Now the recap-shaped object is found inside the reply.
      await seedDay('c7', '2026-12-11');
      llm.reply =
          '好的，以下是总结：\n{"headline":"今日回顾","overview":"去看牙医",'
          '"day_emoji":"🦷","highlights":[{"topic":"牙科","emoji":"🦷","summary":"检查牙齿"}],'
          '"action_items":[{"description":"复诊","priority":"high"}],'
          '"decisions_made":[],"knowledge_nuggets":[],"unresolved_questions":[]}';
      final s = await UserStore(db, llm: llm).buildDailySummary('2026-12-11');
      expect(s['headline'], '今日回顾');
      expect(s['overview'], '去看牙医');
      expect(((s['highlights'] as List).first as Map)['summary'], '检查牙齿');
      expect((s['stats'] as Map)['summarized_conversations'], 1);
      expect(llm.completeCalls, 1, reason: 'one clean parse, no retry needed');
    });

    test('C7: two JSON snippets before the recap object still parse (translation model)', () async {
      // Evidence shape: a leading example object and a later recap object.
      // First-{..last-} is invalid JSON; the richer recap object must win.
      await seedDay('c7b', '2026-12-11');
      llm.reply =
          '示例 {"headline":"示例"} 实际 {"headline":"今日","overview":"牙","highlights":[],'
          '"action_items":[],"decisions_made":[],"knowledge_nuggets":[],"unresolved_questions":[]}';
      final s = await UserStore(db, llm: llm).buildDailySummary('2026-12-11');
      expect(s['headline'], '今日');
      expect((s['stats'] as Map)['summarized_conversations'], 1);
    });

    test('LLM failure retries once, then falls back to titles', () async {
      await seedDay('d3', '2026-11-27');
      llm.failures = 2;
      final s = await UserStore(db, llm: llm).buildDailySummary('2026-11-27');
      expect(s['overview'] as String, contains('标题d3'));
      expect(llm.completeCalls, greaterThanOrEqualTo(2));
    });

    test('auto-generate for yesterday runs once (guard)', () async {
      final y = DateTime.now().subtract(const Duration(days: 1)).toIso8601String().substring(0, 10);
      await seedDay('d4', y);
      llm.reply = '{"headline":"昨日","overview":"昨天，"}';
      final store = UserStore(db, llm: llm);
      final first = await store.ensureYesterdayRecap();
      expect(first, isNotNull);
      expect(store.storedDailySummary(y), isNotNull);
      expect(await store.ensureYesterdayRecap(), isNull, reason: '生成过一次就不再生成');
    });
  });
}

dynamic _tryJson(String s) {
  try {
    return jsonDecode(s);
  } catch (_) {
    return null;
  }
}

class _FakeEmbed implements EmbedSurface {
  Map<String, List<double>> vectorsByText = {};
  int calls = 0;

  @override
  Future<List<List<double>>> embed(List<String> texts) async {
    calls++;
    return [
      for (final t in texts) vectorsByText[t] ?? const [0.05, 0.95],
    ];
  }
}

class _FakeLlm implements LlmSurface {
  String reply = '';
  int failures = 0;
  int completeCalls = 0;

  @override
  Future<LlmReply> complete(List<Map<String, String>> messages, {String? model, double? temperature}) async {
    completeCalls++;
    if (failures > 0) {
      failures--;
      throw LlmException('boom');
    }
    return LlmReply(content: reply, model: model);
  }

  @override
  Stream<String> stream(List<Map<String, String>> messages, {String? model, double? temperature}) async* {
    yield reply;
  }
}

class _FakeVoiceprint implements VoiceprintSurface {
  @override
  Future<List<double>?> embed(Uint8List pcm16, {int sampleRate = 16000}) async => [1.0, 0.0];
}
