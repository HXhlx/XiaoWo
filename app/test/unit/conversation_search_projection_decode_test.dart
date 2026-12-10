// Search DTO round trips must retain the optional Home presentation field.
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/http/api/conversations.dart';
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/backend/schema/structured.dart';

void main() {
  for (final step in <String?>['failed', 'writing_notes', null]) {
    test('search decoder preserves home_step=$step and generated normalization', () {
      final item = ServerConversation(
              id: 'search',
              createdAt: DateTime.utc(2026, 11, 8),
              structured: Structured('Planning', ''),
              status: ConversationStatus.processing)
          .toJson();
      if (step != null) item['home_step'] = step;
      final decoded = decodeConversationSearchResponse({
        'items': [item],
        'current_page': 1,
        'per_page': 1,
        'total_pages': 2,
      });
      expect(decoded.isSuccess, isTrue);
      expect(decoded.items.single.homeStep, step);
      expect(decoded.items.single.status, ConversationStatus.processing);
      expect(decoded.items.single.structured.title, 'Planning');
      expect(decoded.currentPage, 1);
      expect(decoded.totalPages, 2);
    });
  }

  // B7 D-B7-2: a matched conversation with no title yet (a just-synced phone
  // capture) decodes `structured.title: null`. The strict generated item DTO
  // threw `Null field: title` and failed the whole search; the tolerant decode
  // must accept it and use the empty-string fallback.
  test('null structured.title decodes instead of failing the search', () {
    final decoded = decodeConversationSearchResponse({
      'items': [
        {
          'id': 'untitled',
          'created_at': DateTime.utc(2026, 12, 10).toIso8601String(),
          'started_at': DateTime.utc(2026, 12, 10).toIso8601String(),
          'finished_at': DateTime.utc(2026, 12, 10).toIso8601String(),
          'structured': {'title': null, 'overview': '', 'action_items': <String>[]},
          'status': 'completed',
          'transcript_segments': <Object>[],
        },
      ],
      'current_page': 1,
      'per_page': 10,
      'total_pages': 1,
    });
    expect(decoded.isSuccess, isTrue);
    expect(decoded.items.single.id, 'untitled');
    expect(decoded.items.single.structured.title, '');
  });

  test('other nullable notes fields also tolerate null', () {
    final decoded = decodeConversationSearchResponse({
      'items': [
        {
          'id': 'partial-notes',
          'created_at': DateTime.utc(2026, 12, 10).toIso8601String(),
          'started_at': DateTime.utc(2026, 12, 10).toIso8601String(),
          'finished_at': DateTime.utc(2026, 12, 10).toIso8601String(),
          'structured': {'title': null, 'overview': null, 'emoji': null, 'category': null},
          'status': 'completed',
          'transcript_segments': <Object>[],
        },
      ],
      'current_page': 1,
      'total_pages': 1,
    });
    expect(decoded.isSuccess, isTrue);
    expect(decoded.items.single.structured.title, '');
    expect(decoded.items.single.structured.overview, '');
  });
}
