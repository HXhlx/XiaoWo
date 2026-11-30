import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/settings/provider_cards_page.dart';

void main() {
  testWidgets('provider cards hide KWS until its download path is safe', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = ProviderApi(send: (method, path, body) async {
      final response = switch (path) {
        'v1/provider/catalog' => {
            'channels': [
              {
                'id': 'local-llm',
                'label': '本地 LLM (llama.cpp)',
                'capabilities': ['llm'],
                'staticModels': {
                  'llm': ['qwen3-0.6b-q4_k_m']
                },
                'requiresKey': false,
                'requiresModel': false,
                'discoverable': false,
              },
              {
                'id': 'local-kws',
                'label': '本地唤醒词 (KWS)',
                'capabilities': <String>[],
                'staticModels': <String, List<String>>{},
                'requiresKey': false,
                'requiresModel': false,
                'discoverable': false,
              },
            ]
          },
        'v1/provider/settings' => {
            'version': 1,
            'accounts': [
              {'id': 'local-llm'},
              {'id': 'local-kws'},
            ],
            'routing': <String, dynamic>{},
          },
        'v1/provider/active' => <String, dynamic>{},
        'v1/provider/flags' => <String, dynamic>{},
        _ => <String, dynamic>{},
      };
      return http.Response.bytes(
        utf8.encode(jsonEncode(response)),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
    });

    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ProviderCardsPage(apiClient: api),
    ));
    await tester.pumpAndSettle();

    expect(find.text('本地 LLM (llama.cpp)'), findsOneWidget);
    expect(find.text('本地唤醒词 (KWS)'), findsNothing);
  });
}
