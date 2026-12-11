part of 'conversations.dart';

/// Decodes a `/v1/conversations/search` body.
///
/// Items go through [ServerConversation.fromJson], the same tolerant adapter
/// the conversation list uses: it repairs a null `structured.title` (and other
/// nullable notes fields) that the strict generated item DTO would reject with
/// `Null field: title`. That is what broke search whenever a matched
/// conversation had no title yet (a just-synced phone capture). The envelope
/// keeps the generated response's normalization for the page fields.
///
/// [generated] is only a fast path for callers that already parsed the
/// envelope; items are always rebuilt from the raw JSON so a nullable-field
/// repair is never skipped. The list-only Home projection (`home_step`) that
/// older generated DTOs drop is carried through explicitly.
ConversationSearchResult decodeConversationSearchResponse(Map<String, dynamic> json,
    {wire.GeneratedSearchConversationsResponse? generated, int statusCode = 200}) {
  final rawItems = (json['items'] as List?) ?? const [];
  return ConversationSearchResult(
    items: [
      for (final raw in rawItems)
        if (raw is Map) ServerConversation.fromJson(Map<String, dynamic>.from(raw)),
    ],
    currentPage: generated?.currentPage ?? _intField(json['current_page']) ?? 1,
    totalPages: generated?.totalPages ?? _intField(json['total_pages']) ?? 1,
    outcome: ConversationSearchResultOutcome.success,
    statusCode: statusCode,
  );
}

int? _intField(Object? value) => value is int ? value : (value is String ? int.tryParse(value) : null);
