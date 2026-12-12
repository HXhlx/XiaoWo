import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/http/api/conversation_detail_intent.dart';
import 'package:omi/backend/http/api/conversations.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/backend/schema/structured.dart';
import 'package:omi/backend/schema/transcript_segment.dart';
import 'package:omi/pages/conversation_detail/conversation_detail_provider.dart';
import 'package:omi/providers/conversation_provider.dart' show conversationLocalDayKey;

import '../helpers/reprocess_fakes.dart';

/// SCA-6157 C / PR D (#27016): the idle backlog lane runs full processing on a conversation's first
/// explicit open. Only a reader opening the detail page may say so (`X-Omi-Recording-Detail: 1`);
/// background, prefetch, recovery and after-exit reads must not, or they would claim it unseen.
TranscriptSegment _segment(String text) => TranscriptSegment(
      id: text,
      text: text,
      speaker: 'SPEAKER_00',
      isUser: false,
      personId: null,
      translations: const [],
      start: 0,
      end: 1,
    );

ServerConversation _conversation(String id) => ServerConversation(
      id: id,
      createdAt: DateTime(2026, 12, 1),
      structured: Structured('Title', 'Summary'),
      status: ConversationStatus.completed,
      transcriptSegments: [
        TranscriptSegment(
          id: 's',
          text: 'Synthetic speech',
          speaker: 'SPEAKER_00',
          isUser: false,
          personId: null,
          translations: [],
          start: 0,
          end: 3,
        ),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({'uid': 'fixture-user'});
    await SharedPreferencesUtil.init(mirrorNativeAuthToken: false);
  });

  test('the open mark is the header the server already reads for an explicit open', () {
    expect(recordingDetailOpenHeader, 'X-Omi-Recording-Detail');
    expect(conversationDetailHeaders(userOpen: true), {'X-Omi-Recording-Detail': '1'});
    expect(conversationDetailHeaders(userOpen: false), isEmpty);
  });

  test('typed reads carry the mark only when the caller says the reader opened it', () async {
    final sent = <Map<String, String>>[];
    final api = ConversationApi(
        baseUrl: 'http://127.0.0.1:1/',
        send: (request) async {
          sent.add(request.headers);
          return http.Response(jsonEncode(_conversation('c').toJson()), 200);
        });
    // Lifecycle reconciliation, merge recovery and link/citation lookups read this way.
    await api.byId('c');
    expect(sent.last.containsKey(recordingDetailOpenHeader), isFalse);
    await api.byId('c', userInitiated: true);
    expect(sent.last[recordingDetailOpenHeader], '1');
  });

  testWidgets('the detail page reads with the mark; the summary refresh after the reader left does not',
      (tester) async {
    final marked = <String>[];
    final unmarked = <String>[];
    final provider = ConversationDetailProvider(
      assignSpeaker: (id, ids, {isUser, personId, speakerId}) async => true,
      fetchConversationResult: (id) async {
        marked.add(id);
        return (item: _conversation(id), ok: true, inaccessible: false);
      },
      backgroundFetchConversationResult: (id) async {
        unmarked.add(id);
        return (item: null, ok: true, inaccessible: true);
      },
      reprocess: conversationReprocess((id, {appId, requireSpeakerReceipt = false, forceOmi = false}) async => null),
    );
    final opened = _conversation('opened');
    provider.selectedDate = opened.createdAt;
    provider.setCachedConversation(opened);

    // While the page is open, its refresh is the reader's own open.
    expect(await provider.refreshConversation(), isTrue);
    expect(marked, ['opened']);

    // A speaker edit, then the reader leaves: the deferred re-summary read happens with no page open.
    expect(await provider.assignSpeaker(['s'], 'named-person'), isTrue);
    marked.clear();
    provider.dispose();
    await tester.pump(const Duration(seconds: 5));
    expect(unmarked, ['opened']);
    expect(marked, isEmpty);
  });

  test('an ondevice id reopened from the list re-reads its detail and hydrates audio so it can play (D-B12-1)',
      () async {
    // B12 F2: after a restart the phone-only conversation comes from the list
    // cache, which omits audio_files (they live only on the detail read). The
    // provider used to skip the detail read for ondevice ids, leaving
    // hasAudio()==false and the bottom bar's "Audio unavailable" without ever
    // asking the backend. It must now do the ordinary detail read.
    var reads = 0;
    final hydrated = ServerConversation(
      id: 'ondevice-omimobilebatch_1797070843',
      createdAt: DateTime(2026, 12, 12, 10, 20),
      startedAt: DateTime(2026, 12, 12, 10, 20),
      structured: Structured('Phone only', 'Summary'),
      status: ConversationStatus.completed,
      transcriptSegments: const [],
      audioFiles: [
        AudioFile(
          id: 'local-ondevice-omimobilebatch_1797070843',
          uid: 'local-dev-user',
          conversationId: 'ondevice-omimobilebatch_1797070843',
          chunkTimestamps: const [1797070942.237],
          provider: 'local',
          duration: 214.48,
          startedAt: DateTime(2026, 12, 12, 10, 20),
        ),
      ],
    );
    final provider = ConversationDetailProvider(
      fetchConversationResult: (id) async {
        reads++;
        return (item: hydrated, ok: true, inaccessible: false);
      },
    );
    addTearDown(provider.dispose);
    // The list entry: no audio_files, as the list projection omits them.
    final fromList = ServerConversation(
      id: 'ondevice-omimobilebatch_1797070843',
      createdAt: DateTime(2026, 12, 12, 10, 20),
      structured: Structured('Phone only', ''),
      status: ConversationStatus.completed,
    );
    expect(fromList.hasAudio(), isFalse, reason: 'the list projection carries no audio_files');
    provider.selectedDate = conversationLocalDayKey(fromList.createdAt);
    provider.setCachedConversation(fromList);

    expect(await provider.refreshConversation(), isTrue, reason: 'the ondevice detail read lands');
    expect(reads, 1, reason: 'an ondevice id now does the ordinary detail read');
    expect(provider.conversationOrNull?.hasAudio(), isTrue,
        reason: 'the hydrated audio_files make the reopened conversation playable');
  });

  test('an ondevice detail whose server kept no capture stays unplayable (D-B12-1)', () async {
    // The fix must not turn a genuinely audio-less row into a playable one: a
    // detail read that returns no audio_files leaves hasAudio()==false.
    final noAudio = ServerConversation(
      id: 'ondevice-empty_1797000000',
      createdAt: DateTime(2026, 12, 12, 9),
      structured: Structured('Phone only', ''),
      status: ConversationStatus.completed,
    );
    final provider = ConversationDetailProvider(
      fetchConversationResult: (_) async => (item: noAudio, ok: true, inaccessible: false),
    );
    addTearDown(provider.dispose);
    final fromList = ServerConversation(
      id: 'ondevice-empty_1797000000',
      createdAt: DateTime(2026, 12, 12, 9),
      structured: Structured('Phone only', ''),
      status: ConversationStatus.completed,
    );
    provider.selectedDate = conversationLocalDayKey(fromList.createdAt);
    provider.setCachedConversation(fromList);

    await provider.refreshConversation();
    expect(provider.conversationOrNull?.hasAudio(), isFalse, reason: 'no kept capture stays unavailable');
  });

  test('an ondevice row still recording or transcribing is left alone (D-B12-1)', () async {
    // A list row whose capture has yet to commit (in_progress) or is still being
    // transcribed has no detail audio_files yet; the refresh must not swap in a
    // no-audio server row (which would blank the recording dot / spinner out of
    // an in-progress phone-only conversation). It keeps its local state
    // untouched and does not read on a transcribing row (M9-notes2 §3).
    var reads = 0;
    final noAudio = ServerConversation(
      id: 'ondevice-inprog',
      createdAt: DateTime(2026, 12, 12, 11),
      structured: Structured('Phone only', ''),
      status: ConversationStatus.in_progress,
    );
    final provider = ConversationDetailProvider(
      fetchConversationResult: (_) async {
        reads++;
        return (item: noAudio, ok: true, inaccessible: false);
      },
    );
    addTearDown(provider.dispose);
    provider.selectedDate = conversationLocalDayKey(noAudio.createdAt);
    provider.setCachedConversation(noAudio);

    await provider.refreshConversation();
    expect(reads, 0, reason: 'a still-processing ondevice row does not detail-read');
    expect(provider.conversationOrNull?.status, ConversationStatus.in_progress,
        reason: 'the live phone-only conversation is untouched');
  });

  test('a failed/searching ondevice detail read keeps the local row and is not marked inaccessible (D-B12-1)',
      () async {
    // The detail read may 404/err for a local phone-only row; the local object
    // must be kept and must not be flagged detailAccessUnavailable (which the
    // detail page reads as "closed off").
    final fromList = ServerConversation(
      id: 'ondevice-local',
      createdAt: DateTime(2026, 12, 12, 11, 30),
      structured: Structured('Phone only', ''),
      status: ConversationStatus.completed,
      transcriptSegments: const [],
    );
    final provider = ConversationDetailProvider(
      fetchConversationResult: (_) async => (item: null, ok: true, inaccessible: true),
    );
    addTearDown(provider.dispose);
    provider.selectedDate = conversationLocalDayKey(fromList.createdAt);
    provider.setCachedConversation(fromList);

    expect(await provider.refreshConversation(), isFalse);
    expect(provider.conversationOrNull, same(fromList), reason: 'the local row survives a failed detail read');
    expect(provider.detailAccessUnavailable, isFalse, reason: 'a local phone row is never "inaccessible"');
  });

  test('a completed ondevice detail read only merges the capture, never replaces the local row (D-B12-1)', () async {
    // M9-notes2 §3: only `audio_files` (and its dense-artifact stamp) from the
    // detail read is merged; the rest of the local object (transcript, title,
    // source) is left as the list had it.
    final hydrated = ServerConversation(
      id: 'ondevice-merge',
      createdAt: DateTime(2026, 12, 12, 12),
      structured: Structured('Server title', ''),
      status: ConversationStatus.completed,
      transcriptSegments: [
        _segment('server line'),
      ],
      audioFiles: [
        AudioFile(
          id: 'local-ondevice-merge',
          uid: 'u',
          conversationId: 'ondevice-merge',
          chunkTimestamps: const [1797072000.0],
          provider: 'local',
          duration: 30,
          startedAt: DateTime(2026, 12, 12, 12),
        ),
      ],
    );
    final provider = ConversationDetailProvider(
      fetchConversationResult: (_) async => (item: hydrated, ok: true, inaccessible: false),
    );
    addTearDown(provider.dispose);
    final fromList = ServerConversation(
      id: 'ondevice-merge',
      createdAt: DateTime(2026, 12, 12, 12),
      structured: Structured('Local title', ''),
      status: ConversationStatus.completed,
      transcriptSegments: [_segment('local line')],
    );
    provider.selectedDate = conversationLocalDayKey(fromList.createdAt);
    provider.setCachedConversation(fromList);

    await provider.refreshConversation();
    final merged = provider.conversationOrNull;
    expect(merged?.hasAudio(), isTrue, reason: 'the capture is merged for playback');
    expect(merged?.transcriptSegments.single.text, 'local line',
        reason: 'the detail read does not replace the local transcript');
    expect(merged?.structured.title, 'Local title', reason: 'the local row keeps its own title');
  });
}
