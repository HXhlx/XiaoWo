import 'dart:convert';

import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/schema/action_item.dart';
import 'package:omi/backend/schema/daily_summary.dart';
import 'package:omi/backend/schema/daily_summary_repair.dart';
import 'package:omi/backend/schema/gen/action_items_folders_wire.g.dart' as action_wire;
import 'package:omi/backend/schema/gen/search_wire.g.dart' as search_wire;
import 'package:omi/backend/schema/gen/users_wire.g.dart' as wire;
import 'package:omi/env/env.dart';

Map<String, dynamic> _responseObject(String body) {
  final decoded = jsonDecode(body);
  if (decoded is! Map<String, dynamic>) throw const FormatException('Expected a JSON object');
  return decoded;
}

/// One folder tile in the search overlay.
class SearchFolderCount {
  const SearchFolderCount({required this.id, required this.name, required this.icon, required this.color, this.count});

  final String id;
  final String name;
  final String icon;
  final String color;

  /// Null when the server could not count it; the tile then shows no number.
  final int? count;
}

/// What the search overlay shows before anything is typed: how many of each thing there are.
/// Every count is decoration: null (an older backend without the route) never hides a tile.
class SearchOverview {
  const SearchOverview({
    this.starred,
    this.folders = const [],
    this.recaps,
    this.memories,
    this.people,
    this.places,
  });

  final int? starred;
  final List<SearchFolderCount> folders;
  final int? recaps;
  final int? memories;
  final int? people;
  final int? places;

  factory SearchOverview.fromGenerated(search_wire.GeneratedSearchOverviewResponse generated) {
    return SearchOverview(
      starred: generated.starred,
      recaps: generated.recaps,
      memories: generated.memories,
      people: generated.people,
      places: generated.places,
      folders: [
        for (final f in generated.folders ?? const <search_wire.GeneratedSearchOverviewFolder>[])
          SearchFolderCount(id: f.id, name: f.name, icon: f.icon, color: f.color, count: f.count),
      ],
    );
  }
}

/// `GET /v1/search/overview`. A missing route remains a distinct failure.
Future<ApiResult<SearchOverview>> getSearchOverview({ApiSend? send}) => executeApi(
      request: ApiRequest(url: '${Env.apiBaseUrl}v1/search/overview', method: 'GET'),
      send: send,
      decode: (body) => SearchOverview.fromGenerated(search_wire.GeneratedSearchOverviewResponse.fromJson(
        _responseObject(body),
      )),
    );

/// `GET /v1/users/daily-summaries/search`: recaps whose words match [query], newest first.
Future<ApiResult<List<DailySummary>>> searchDailySummaries(String query, {int limit = 10, ApiSend? send}) => executeApi(
      request: ApiRequest(
        url: '${Env.apiBaseUrl}v1/users/daily-summaries/search?query=${Uri.encodeQueryComponent(query)}&limit=$limit',
        method: 'GET',
      ),
      send: send,
      decode: (body) {
        final response = wire.GeneratedDailySummariesResponse.fromJson(repairDailySummariesWire(_responseObject(body)));
        return [
          for (final summary in response.summaries ?? const <wire.GeneratedDailySummaryResponse>[])
            DailySummary.fromGenerated(summary),
        ];
      },
    );

/// `GET /v1/action-items/search`: tasks semantically close to [query].
Future<ApiResult<List<ActionItemWithMetadata>>> searchActionItems(String query, {int limit = 10, ApiSend? send}) =>
    executeApi(
      request: ApiRequest(
        url: '${Env.apiBaseUrl}v1/action-items/search?query=${Uri.encodeQueryComponent(query)}&limit=$limit',
        method: 'GET',
      ),
      send: send,
      decode: (body) => action_wire.GeneratedActionItemsSearchResponse.fromJson(_responseObject(body)).actionItems,
    );

/// A memory matched by search: enough to show the row and find it again on the Memories page.
class MemorySearchHit {
  const MemorySearchHit({required this.id, required this.content});

  final String id;
  final String content;
}

/// `GET /memory/search`: the memories the user sees by default whose content matches [query].
///
/// D-B12-4: decode tolerantly. The embedded backend answers the minimal local
/// shape `{items:[{id, content}], query}`, while the hosted service answers the
/// full product-search envelope (`archive_default_visible`, `global_read_gate`,
/// `policy`, `rollout`, per-item `memory_id`, …). The app used to force the
/// strict product envelope decode here, so the minimal body threw, the whole
/// "记忆" kind came back failed, and the search page showed 「部分结果无法加载」
/// over otherwise working results. Prefer the product decode when that envelope
/// is present, otherwise fall back to the minimal `items` list.
Future<ApiResult<List<MemorySearchHit>>> searchMemories(String query, {int limit = 10, ApiSend? send}) => executeApi(
      request: ApiRequest(
        url: '${Env.apiBaseUrl}memory/search?query=${Uri.encodeQueryComponent(query)}&limit=$limit',
        method: 'GET',
      ),
      send: send,
      decode: (body) {
        final object = _responseObject(body);
        final product = _decodeProductMemorySearch(object);
        if (product != null) {
          return [
            for (final item in product) MemorySearchHit(id: item.memoryId, content: item.content),
          ];
        }
        final rawItems = object['items'];
        if (rawItems is List) {
          return [
            for (final raw in rawItems)
              if (raw is Map<String, dynamic>)
                MemorySearchHit(
                    id: _stringField(raw, 'memory_id', 'id') ?? '', content: _stringField(raw, 'content') ?? ''),
          ];
        }
        return const <MemorySearchHit>[];
      },
    );

/// The full hosted envelope, or null when any required product field is absent
/// (the embedded backend omits it) or an item is not in product shape.
List<search_wire.GeneratedProductMemorySearchItem>? _decodeProductMemorySearch(Map<String, dynamic> object) {
  try {
    return search_wire.GeneratedProductMemorySearchResponse.fromJson(object).items;
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
}

String? _stringField(Map<String, dynamic> json, String first, [String? second]) {
  for (final name in [first, if (second != null) second]) {
    final value = json[name];
    if (value is String) return value;
  }
  return null;
}
