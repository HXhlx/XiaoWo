import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/owner_voiceprint_controller.dart';
import 'package:omi/pages/onboarding/local/owner_voiceprint_step.dart';
import 'package:omi/ui/ui.dart';

void main() {
  testWidgets('shows three prompts and finish is disabled until all recorded', (tester) async {
    void Function(Uint8List)? feed;
    final controller = OwnerVoiceprintController(
      startMic: (onPcm) async => feed = onPcm,
      stopMic: () {},
      compute: (_) async => buildOwnerVoiceprint(
        embeddings: [
          Float32List.fromList([1, 0])
        ],
        sampleSeconds: 15,
      ),
    );
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: OwnerVoiceprintStep(
          controller: controller,
          modelReady: () async => true,
          onDone: () async {},
          onSkip: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsOneWidget);
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).onPressed, isNull);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
      feed!(Uint8List(16000 * 2 * 6));
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
    }
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).onPressed, isNotNull);
  });
}