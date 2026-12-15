import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/http/api/conversations.dart';
import 'package:omi/backend/http/api/search.dart';
import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/action_item.dart';
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/backend/schema/daily_summary.dart';
import 'package:omi/backend/schema/folder.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/pages/search/global_search.dart';
import 'package:omi/providers/folder_provider.dart';
import 'package:omi/ui/ui.dart';

/// B7 D-B7-3: the semantic-model download hint must be free of its previous
/// dead-end — it rendered only after a successful search returned rows, so
/// an empty result (the very state where a missing model is most likely)
/// hid the download button entirely. The hint must reach that empty state.

class _ScriptedSource extends GlobalSearchSource {
  Future<ConversationSearchResult> Function(String query)? onConversations;

  static const _empty = ConversationSearchResult(
      items: [], currentPage: 1, totalPages: 1, outcome: ConversationSearchResultOutcome.success);

  @override
  Future<ApiResult<SearchOverview>> overview() async =>
      const ApiFailure(ApiProblem(ApiProblemKind.notFound, statusCode: 404));

  @override
  Future<ConversationSearchResult> conversations(String query,
          {String? speakerId, DateTime? startDate, DateTime? endDate, bool includeNoise = false}) =>
      onConversations?.call(query) ?? Future.value(_empty);

  @override
  Future<List<ServerConversation>> conversationsIn({String? folderId, bool starred = false}) async => const [];

  @override
  Future<ApiResult<List<DailySummary>>> recaps(String query) async => const ApiSuccess(<DailySummary>[]);

  @override
  Future<ApiResult<List<ActionItemWithMetadata>>> tasks(String query) async =>
      const ApiSuccess(<ActionItemWithMetadata>[]);

  @override
  Future<ApiResult<List<MemorySearchHit>>> memories(String query) async => const ApiSuccess(<MemorySearchHit>[]);
}

Future<void> _pumpSearch(WidgetTester tester, GlobalSearchSource source) {
  return tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider(create: (_) => FolderProvider(foldersFetcher: () async => <Folder>[])),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: GlobalSearchPage(initialQuery: 'bluetooth', source: source)),
    ),
  ));
}

void main() {
  tearDown(() => modelsRootOverrideForTesting = null);

  testWidgets('the semantic hint reaches the empty-results state', (tester) async {
    // Point the model dir at an empty path so isOnDeviceModelDownloaded is
    // false and the hint is eligible to render -- no network, no real files.
    modelsRootOverrideForTesting = '.dart_tool/q2-empty-models';
    final source = _ScriptedSource(); // empty conversations
    await _pumpSearch(tester, source);
    await tester.pump(); // let initState's _run schedule
    await tester.pump(const Duration(milliseconds: 350)); // past the debounce
    await tester.pumpAndSettle();
    // _SemanticSearchHint._check awaits a real filesystem stat; run the real
    // event loop so it resolves and calls setState. Wait for the hint instead
    // of assuming a fixed 80 ms is enough: on a loaded CI runner the stat
    // chain can land after the old four-pump window and fail a healthy hint.
    final hintCard = find.byKey(const ValueKey('search_semantic_hint_card'));
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (hintCard.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }

    expect(find.byType(OmiEmptyState), findsOneWidget, reason: 'no rows shows the empty state');
    expect(find.byKey(const ValueKey('search_semantic_hint_card')), findsOneWidget,
        reason: 'a missing embed model stays reachable even with no results');
    expect(find.byKey(const ValueKey('search_semantic_hint_download')), findsOneWidget);
  });
}
