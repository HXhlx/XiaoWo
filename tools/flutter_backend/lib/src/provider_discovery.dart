import 'dart:convert';
import 'dart:io';

import 'provider_catalog.dart';

/// Fetch a channel's live `/models` list with its own key, keep only models
/// this channel can serve with that key, and order free ids first.
///
/// Models endpoints carry no price field, so the free order comes from the
/// descriptor's curated `freeModels`.
Future<List<String>> fetchProviderModels({
  required ProviderDescriptor descriptor,
  required String base,
  required String key,
  required ProviderCapability capability,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    for (final url in modelUrlCandidates(base, descriptor)) {
      try {
        final request = await client.getUrl(Uri.parse(url)).timeout(timeout);
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
        final response = await request.close().timeout(timeout);
        if (response.statusCode != 200) {
          await response.drain<void>();
          continue;
        }
        final body = await utf8.decoder.bind(response).join().timeout(timeout);
        final decoded = jsonDecode(body);
        final data = decoded is Map ? decoded['data'] : null;
        if (data is! List) continue;
        final ids = data.map((e) => e is Map ? e['id'] : null).whereType<String>();
        final hosted = ids.where((id) => isPlatformHostedModel(descriptor.id, id));
        return sortFreeFirst(
          filterModels(capability, hosted),
          free: descriptor.freeModels[capability.name] ?? const [],
        );
      } catch (_) {
        // Try the next candidate URL / report no models.
      }
    }
    return const [];
  } finally {
    client.close(force: true);
  }
}

/// Free ids first (in their curated order), then the rest in their given order.
List<String> sortFreeFirst(Iterable<String> ids, {required List<String> free}) {
  final all = ids.toSet();
  final out = <String>[];
  for (final id in free) {
    if (all.remove(id)) out.add(id);
  }
  out.addAll(all);
  return out;
}