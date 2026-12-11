import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/schema/daily_summary.dart';
import 'package:omi/backend/schema/daily_summary_repair.dart';
import 'package:omi/backend/schema/gen/users_wire.g.dart' as wire;

/// D-B7b-3: the app's daily-summary decoder broke on legacy rows whose list
/// fields (`highlights`, ...) were persisted as plain strings instead of objects
/// (the pre-Q2 backend shape), throwing
/// `FormatException: Missing required field: list item` on every list fetch.
/// These tests pin the repair that coerces a legacy row before the generated
/// decoder runs, so old recaps render instead of hiding the whole list.
void main() {
  group('repairDailySummariesWire', () {
    test('coerces legacy string-list highlights into objects', () {
      final envelope = repairDailySummariesWire({
        'summaries': [
          {
            'id': 'summary-2026-12-08',
            'date': '2026-12-08',
            'headline': '15 段对话',
            'overview': '未命名对话',
            'highlights': ['未命名对话', '周末吃了红烧肉'],
            'action_items': <Object>[],
          },
        ],
      });
      final row = (envelope['summaries'] as List).first as Map<String, dynamic>;
      final highlights = row['highlights'] as List;
      expect(highlights, isNotEmpty);
      for (final h in highlights) {
        expect(h, isA<Map>(), reason: 'each legacy string becomes an object entry');
        expect((h as Map)['topic'], isA<String>());
      }
      expect((highlights.last as Map)['topic'], '周末吃了红烧肉');
    });

    test('leaves already-object rows untouched', () {
      final original = <String, dynamic>{
        'summaries': [
          {
            'id': 's1',
            'highlights': [
              {
                'topic': 't',
                'emoji': '💡',
                'summary': '',
                'conversation_ids': <String>['c1']
              },
            ],
            'action_items': <Object>[],
          },
        ],
      };
      final out = repairDailySummariesWire(original);
      expect(out, same(original), reason: 'no change -> the same map is returned');
    });
  });

  group('repairDailySummaryRecord', () {
    test('a legacy summary still decodes through the generated model', () {
      final row = repairDailySummaryRecord({
        'id': 'summary-2026-12-08',
        'date': '2026-12-08',
        'headline': '15 段对话',
        'overview': '未命名对话',
        'day_emoji': '📝',
        'highlights': ['未命名对话', '看牙医'],
        'action_items': ['买牙膏'],
        'decisions_made': ['补牙'],
        'knowledge_nuggets': ['智齿要观察'],
        'unresolved_questions': ['什么时候复查'],
        'stats': {'total_conversations': 2, 'total_duration_minutes': 5, 'action_items_count': 1},
        'locations': <Object>[],
        'memories_learned': <Object>[],
      });
      final summary = DailySummary.fromGenerated(wire.GeneratedDailySummaryResponse.fromJson(row));
      expect(summary.headline, '15 段对话');
      expect(summary.highlights.map((h) => h.topic).toList(), ['未命名对话', '看牙医']);
      expect(summary.actionItems.map((a) => a.description).toList(), ['买牙膏']);
      expect(summary.decisionsMade.map((d) => d.decision).toList(), ['补牙']);
      expect(summary.knowledgeNuggets.map((k) => k.insight).toList(), ['智齿要观察']);
      expect(summary.unresolvedQuestions.map((q) => q.question).toList(), ['什么时候复查']);
      expect(summary.stats.totalConversations, 2);
    });

    test('an empty string-list highlights row does not throw through fromJson', () {
      final row = repairDailySummaryRecord({
        'id': 'summary-empty',
        'date': '2026-12-09',
        'headline': '这一天没有记录',
        'overview': '',
        'day_emoji': '📝',
        'highlights': <String>[],
        'stats': {'total_conversations': 0, 'total_duration_minutes': 0, 'action_items_count': 0},
      });
      final summary = DailySummary.fromGenerated(wire.GeneratedDailySummaryResponse.fromJson(row));
      expect(summary.highlights, isEmpty);
      expect(summary.stats.totalConversations, 0);
    });
  });

  group('DailySummary.fromJson', () {
    test('tolerates a legacy string-highlights payload', () {
      final json = jsonDecode('''
        {
          "id":"summary-2026-12-08","date":"2026-12-08","headline":"15 段对话",
          "overview":"未命名对话","day_emoji":"📝",
          "highlights":["未命名对话"],
          "stats":{"total_conversations":1,"total_duration_minutes":3,"action_items_count":0}
        }
      ''') as Map<String, dynamic>;
      final s = DailySummary.fromJson(json);
      expect(s.highlights.single.topic, '未命名对话');
    });
  });
}
