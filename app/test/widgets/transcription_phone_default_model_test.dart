import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/l10n/app_localizations_en.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/models/subscription.dart';
import 'package:omi/pages/settings/transcription_settings_page.dart';
import 'package:omi/providers/capture_provider.dart';
import 'package:omi/providers/usage_provider.dart';
import 'package:omi/ui/ui.dart';

class _Capture extends ChangeNotifier implements CaptureProvider {
  @override
  bool get havingRecordingDevice => false;
  @override
  Future<void> onTranscriptionSettingsChanged() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FreeUsage extends ChangeNotifier implements UsageProvider {
  @override
  bool get showSubscriptionUI => true;
  @override
  UserSubscriptionResponse? get subscription => UserSubscriptionResponse(
        subscription: Subscription(plan: PlanType.basic, status: SubscriptionStatus.active),
        transcriptionSecondsUsed: 0,
        transcriptionSecondsLimit: 18000,
        wordsTranscribedUsed: 0,
        wordsTranscribedLimit: 0,
        insightsGainedUsed: 0,
        insightsGainedLimit: 0,
      );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Capture capture;
  late _FreeUsage usage;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    modelsRootOverrideForTesting = null;
    capture = _Capture();
    usage = _FreeUsage();
  });

  tearDown(() {
    capture.dispose();
    usage.dispose();
  });

  testWidgets('"This phone" defaults to the shared SenseVoice model (~240 MB)', (tester) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<CaptureProvider>.value(value: capture),
        ChangeNotifierProvider<UsageProvider>.value(value: usage),
      ],
      child: MaterialApp(
        theme: buildOmiTheme(brightness: Brightness.light).copyWith(platform: TargetPlatform.android),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const TranscriptionSettingsPage(choosePhone: true),
      ),
    ));
    // Settle the picker and the model-presence check (models root is empty).
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    final megabytes = (kOnDeviceModelSizeBytes['local-sensevoice']! / (1024 * 1024)).round();
    expect(megabytes, 228, reason: 'the catalog size is ~228 MiB, shown as ~240 MB decimal');
    expect(find.byKey(const Key('transcription_phone_model')), findsOneWidget);
    // The download row names SenseVoice's size, not the old whisper tiny 75 MB.
    expect(find.text('$megabytes MB download'), findsOneWidget);
    expect(find.text('75 MB download'), findsNothing);
    expect(find.byKey(const Key('transcription_phone_download_now')), findsOneWidget);
    // SenseVoice is the active default, so the size picker below is the whisper
    // backup (not a plain "Model" that could be read as the active engine). This
    // renders in the download state too, so no model needs to be on disk.
    final l10n = AppLocalizationsEn();
    expect(find.text(l10n.whisperBackupModelLabel), findsOneWidget);
    expect(find.text(l10n.whisperBackupModelHint), findsOneWidget);
  });
}
