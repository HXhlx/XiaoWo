import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import 'package:omi/backend/http/api/conversations.dart';
import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/backend/http/api/search.dart';
import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/schema/action_item.dart';
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/backend/schema/daily_summary.dart';
import 'package:omi/backend/schema/folder.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/local_backend/model_bootstrap.dart';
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

Future<void> _pumpSearch(
  WidgetTester tester,
  GlobalSearchSource source, {
  ModelBootstrap? bootstrap,
  ProviderApi? apiClient,
  TextScaler? textScaler,
}) {
  return tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider(create: (_) => FolderProvider(foldersFetcher: () async => <Folder>[])),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => textScaler == null
          ? child!
          : MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: textScaler),
              child: child!,
            ),
      home: Scaffold(
        body: GlobalSearchPage(
          initialQuery: 'bluetooth',
          source: source,
          bootstrap: bootstrap,
          apiClient: apiClient,
        ),
      ),
    ),
  ));
}

Future<void> _waitForHint(WidgetTester tester, {bool present = true}) async {
  final hintCard = find.byKey(const ValueKey('search_semantic_hint_card'));
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (hintCard.evaluate().isEmpty == present && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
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
    await _waitForHint(tester);

    expect(find.byType(OmiEmptyState), findsOneWidget, reason: 'no rows shows the empty state');
    expect(find.byKey(const ValueKey('search_semantic_hint_card')), findsOneWidget,
        reason: 'a missing embed model stays reachable even with no results');
    expect(find.byKey(const ValueKey('search_semantic_hint_download')), findsOneWidget);
    expect(
      find.text('Download to search by meaning. Otherwise, search uses keywords.'),
      findsOneWidget,
      reason: 'the hint names what the download buys, not the old model label',
    );
    expect(find.text('103 MB download'), findsOneWidget,
        reason: 'the reader sees the model size before starting the download');
  });

  testWidgets('an existing model repairs a lost activation only on retry, without downloading', (tester) async {
    var reports = 0;
    var downloads = 0;
    var activated = false;
    final bootstrap = ModelBootstrap(
      ready: (id, model) async => true,
      download: (id, model, onProgress) async {
        downloads++;
        return 1;
      },
    );
    final api = ProviderApi(
      send: (method, path, body) async {
        if (method == 'GET' && path == 'v1/provider/active') {
          return http.Response(
            jsonEncode({
              'embed': activated ? ['local-embed'] : <String>[],
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        reports++;
        activated = true;
        return http.Response(
          jsonEncode({'activated': true}),
          200,
          headers: const {'content-type': 'application/json'},
        );
      },
    );

    await _pumpSearch(tester, _ScriptedSource(), bootstrap: bootstrap, apiClient: api);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await _waitForHint(tester);

    expect(reports, 0, reason: 'entering search only probes, it never reports');
    expect(downloads, 0, reason: 'an existing model is never downloaded again');
    expect(find.byKey(const ValueKey('search_semantic_hint_download')), findsOneWidget);
    expect(find.text('Try Again'), findsOneWidget);
    expect(find.text('103 MB download'), findsNothing,
        reason: 'an already-downloaded model only needs its activation repaired');
    expect(find.text('Download to search by meaning. Otherwise, search uses keywords.'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('search_semantic_hint_download')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(reports, 1, reason: 'the explicit retry reports the same on-disk model');
    expect(downloads, 0);
    expect(find.byKey(const ValueKey('search_semantic_hint_card')), findsNothing);
  });

  testWidgets('a ready and active model shows no hint and writes nothing', (tester) async {
    var reports = 0;
    var downloads = 0;
    var activeReads = 0;
    final bootstrap = ModelBootstrap(
      ready: (id, model) async => true,
      download: (id, model, onProgress) async {
        downloads++;
        return 1;
      },
    );
    final api = ProviderApi(
      send: (method, path, body) async {
        if (method == 'GET' && path == 'v1/provider/active') {
          activeReads++;
          return http.Response(
            jsonEncode({
              'embed': ['local-embed'],
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        reports++;
        return http.Response(
          jsonEncode({'activated': true}),
          200,
          headers: const {'content-type': 'application/json'},
        );
      },
    );

    await _pumpSearch(tester, _ScriptedSource(), bootstrap: bootstrap, apiClient: api);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();

    expect(activeReads, greaterThan(0));
    expect(reports, 0);
    expect(downloads, 0);
    expect(find.byKey(const ValueKey('search_semantic_hint_card')), findsNothing);
  });

  testWidgets('an active-list read failure retries read-only before any repair write', (tester) async {
    var activeReadFailed = true;
    var active = false;
    var reports = 0;
    var downloads = 0;
    final bootstrap = ModelBootstrap(
      ready: (id, model) async => true,
      download: (id, model, onProgress) async {
        downloads++;
        return 1;
      },
    );
    final api = ProviderApi(
      send: (method, path, body) async {
        if (method == 'GET' && path == 'v1/provider/active') {
          if (activeReadFailed) return http.Response('error', 500);
          return http.Response(
            jsonEncode({
              'embed': active ? ['local-embed'] : <String>[],
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        reports++;
        active = true;
        return http.Response(
          jsonEncode({'activated': true}),
          200,
          headers: const {'content-type': 'application/json'},
        );
      },
    );

    await _pumpSearch(tester, _ScriptedSource(), bootstrap: bootstrap, apiClient: api);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await _waitForHint(tester);

    expect(reports, 0, reason: 'a failed read never writes or starts a download');
    expect(downloads, 0);
    expect(find.text('Check your connection and try again.'), findsOneWidget);
    expect(find.text('103 MB download'), findsNothing);

    activeReadFailed = false;
    await tester.tap(find.byKey(const ValueKey('search_semantic_hint_download')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(reports, 0, reason: 'the retry first re-reads activation only');
    expect(downloads, 0);
    expect(find.text('Model downloaded'), findsOneWidget);
    expect(find.text('Try Again'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('search_semantic_hint_download')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(reports, 1, reason: 'the confirmed inactive model is repaired on the explicit retry');
    expect(downloads, 0);
    expect(find.byKey(const ValueKey('search_semantic_hint_card')), findsNothing);
  });

  testWidgets('the semantic hint does not overflow at 2x text', (tester) async {
    modelsRootOverrideForTesting = '.dart_tool/q2-large-text-models';
    await _pumpSearch(tester, _ScriptedSource(), textScaler: const TextScaler.linear(2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await _waitForHint(tester);

    expect(find.byKey(const ValueKey('search_semantic_hint_card')), findsOneWidget);
    expect(find.byKey(const ValueKey('search_semantic_hint_download')), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'the icon, copy and action reflow instead of overflowing');
  });
}
