/// Conversation wire model — mirrors Omi `Conversation` from
/// `docs/api-reference/app-client-openapi.json`.
library;

class TranscriptSegment {
  TranscriptSegment({
    required this.text,
    required this.isUser,
    required this.start,
    required this.end,
    this.speaker = 'SPEAKER_00',
    this.speakerId,
    this.personId,
    this.id,
    this.speakerIdScope,
    this.speakerLabelSource,
  });

  factory TranscriptSegment.fromJson(Map<String, dynamic> j) => TranscriptSegment(
    text: j['text'] as String,
    isUser: j['is_user'] as bool? ?? true,
    start: (j['start'] as num).toDouble(),
    end: (j['end'] as num).toDouble(),
    speaker: j['speaker'] as String? ?? 'SPEAKER_00',
    speakerId: j['speaker_id'] as int?,
    personId: j['person_id'] as String?,
    id: j['id'] as String?,
    speakerIdScope: j['speaker_id_scope'] as String?,
    speakerLabelSource: j['speaker_label_source'] as String?,
  );

  final String text;
  final bool isUser;
  final double start;
  final double end;
  final String speaker;
  final int? speakerId;
  final String? personId;

  /// Stable server id the clients echo back in `segment_ids` when a user names
  /// this line. Null for a freshly decoded upload until [ConversationStore]
  /// stamps the DB row id.
  final String? id;

  /// Which capture a `speaker_id` belongs to (`stream_speaker` + this scope
  /// pair a voice across recording pieces).
  final String? speakerIdScope;

  /// `manual`, `auto` or `carried` — how the current label was made.
  final String? speakerLabelSource;

  TranscriptSegment copyWith({
    String? id,
    String? speaker,
    int? speakerId,
    String? personId,
    bool? isUser,
    String? speakerIdScope,
    String? speakerLabelSource,
  }) => TranscriptSegment(
    text: text,
    isUser: isUser ?? this.isUser,
    start: start,
    end: end,
    speaker: speaker ?? this.speaker,
    speakerId: speakerId ?? this.speakerId,
    personId: personId ?? this.personId,
    id: id ?? this.id,
    speakerIdScope: speakerIdScope ?? this.speakerIdScope,
    speakerLabelSource: speakerLabelSource ?? this.speakerLabelSource,
  );

  Map<String, dynamic> toJson() => {
    if (id != null) 'id': id,
    'text': text,
    'is_user': isUser,
    'start': start,
    'end': end,
    'speaker': speaker,
    if (speakerId != null) 'speaker_id': speakerId,
    if (personId != null) 'person_id': personId,
    if (speakerIdScope != null) 'speaker_id_scope': speakerIdScope,
    if (speakerLabelSource != null) 'speaker_label_source': speakerLabelSource,
  };
}

/// Minimal structural projection of the Omi Conversation. Fields kept are the
/// subset the desktop + mobile clients actually read on list/get; the full
/// upstream schema carries ~80 fields (app_results, audio_files, capture_…)
/// that a local build supplies as defaults.
class Conversation {
  Conversation({
    required this.id,
    required this.startedAt,
    this.finishedAt,
    this.status = 'processing',
    this.source = 'desktop',
    this.language = 'zh',
    this.title,
    this.visibility = 'private',
    this.transcript,
    this.photos = const [],
    this.discarded = false,
    this.audioFile,
    this.conversationAudio,
    this.structured,
    this.appResults,
    this.suggestedSummarizationApps,
    this.homeStep,
    this.geolocation,
  });

  factory Conversation.fromJson(Map<String, dynamic> j) => Conversation(
    id: j['id'] as String,
    startedAt: DateTime.parse(j['started_at'] as String),
    finishedAt: j['finished_at'] == null ? null : DateTime.parse(j['finished_at'] as String),
    status: j['status'] as String? ?? 'processing',
    source: j['source'] as String? ?? 'desktop',
    language: j['language'] as String? ?? 'zh',
    title: j['title'] as String?,
    visibility: j['visibility'] as String? ?? 'private',
    transcript: (j['transcript'] as List?)?.map((e) => TranscriptSegment.fromJson(e as Map<String, dynamic>)).toList(),
    photos: (j['photos'] as List?)?.whereType<Map>().map((e) => Map<String, Object?>.from(e)).toList() ?? const [],
    discarded: j['discarded'] as bool? ?? false,
    homeStep: j['home_step'] as String?,
    geolocation: j['geolocation'] is Map ? Map<String, dynamic>.from(j['geolocation'] as Map) : null,
  );

  final String id;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final String status;
  final String source;
  final String language;
  final String? title;
  final String visibility;
  final List<TranscriptSegment>? transcript;
  final List<Map<String, Object?>> photos;
  final bool discarded;

  /// Kept-capture playback wiring, set by `ConversationStore.get` when the
  /// capture kept audio (local-diar active): one `audio_files` entry and the
  /// `conversation_audio` spans stamp, both in the remote wire shape the app's
  /// transcript-seek player already consumes. Null when nothing was kept.
  final Map<String, Object?>? audioFile;
  final Map<String, Object?>? conversationAudio;

  /// The `structured` column payload (notes/action-item JSON), decoded on read
  /// by `ConversationStore.get`. Emitted as an object — the client decoder
  /// requires the key to exist and be non-null (GeneratedStructured tolerates
  /// an empty one).
  final Map<String, dynamic>? structured;

  /// Conversation-processing app outputs (`{app_id, content}`), null when no
  /// app ran. The client reads these as `apps_results`.
  final List<Map<String, dynamic>>? appResults;

  /// Apps the client may offer to re-run on this conversation. Null leaves the
  /// key off the wire; the client defaults it to an empty list.
  final List<String>? suggestedSummarizationApps;

  /// Home-side processing state, emitted as `home_step`. This backend has no
  /// server-side home pipeline to wait for: a completed conversation that
  /// owns a transcript is `ready`, which `ConversationStore` stamps on read.
  /// Null leaves the key off the wire, and the client then guesses from
  /// title/overview/transcript — a list read carries none of them, so such a
  /// row shows as still transcribing.
  final String? homeStep;

  /// The recording's place (`Geolocation` JSON: latitude, longitude, altitude,
  /// accuracy, captured_at, capture_source). Null for older conversations and
  /// for recordings made without a location. It never leaves the phone.
  final Map<String, dynamic>? geolocation;

  Map<String, dynamic> toJson() => {
    'id': id,
    'started_at': startedAt.toIso8601String(),
    'created_at': startedAt.toIso8601String(),
    'finished_at': finishedAt?.toIso8601String(),
    'status': status,
    'source': source,
    'language': language,
    if (title != null) 'title': title,
    'visibility': visibility,
    if (transcript != null) 'transcript': transcript!.map((s) => s.toJson()).toList(),
    'transcript_segments': transcript?.map((s) => s.toJson()).toList() ?? const <Object>[],
    if (photos.isNotEmpty) 'photos': photos,
    'discarded': discarded,
    'structured': structured ?? <String, dynamic>{},
    // Local-build defaults that client UI reads and tolerates missing.
    'apps_results': appResults ?? <Object>[],
    if (suggestedSummarizationApps != null) 'suggested_summarization_apps': suggestedSummarizationApps,
    'audio_files': audioFile == null ? <Object>[] : [audioFile],
    'recording': audioFile != null,
    if (conversationAudio != null) 'conversation_audio': conversationAudio,
    if (homeStep != null) 'home_step': homeStep,
    'geolocation': geolocation,
  };
}
