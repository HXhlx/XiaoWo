import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/action_item.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/action_items/action_items_page.dart';
import 'package:omi/pages/home/plan_refresh_on_resume.dart';
import 'package:omi/providers/action_items_provider.dart';
import 'package:omi/providers/goals_provider.dart';
import 'package:omi/providers/task_integration_provider.dart';
import 'package:omi/providers/usage_provider.dart';
import 'package:omi/utils/platform/platform_manager.dart';

class _CountingUsageProvider extends UsageProvider {
  _CountingUsageProvider() : super(subscriptionRequest: () async => null);

  int resumeRefreshes = 0;

  @override
  Future<void> refreshOnResume({required bool signedIn}) async {
    resumeRefreshes++;
  }
}

class _CountingTaskIntegrationProvider extends TaskIntegrationProvider {
  _CountingTaskIntegrationProvider() : super(fetchStatus: () async => null);

  int loads = 0;

  @override
  Future<void> loadFromBackend({bool forceRefresh = false, bool silent = false, bool refreshApplePermission = true}) {
    loads++;
    return Future<void>.value();
  }
}

void main() {
  for (final localForkBuild in [true, false]) {
    testWidgets('foreground resume ${localForkBuild ? 'skips' : 'keeps'} plan refresh', (tester) async {
      final usage = _CountingUsageProvider();
      addTearDown(usage.dispose);
      await tester.pumpWidget(
        ChangeNotifierProvider<UsageProvider>.value(
          value: usage,
          child: PlanRefreshOnResume(
            localForkBuild: localForkBuild,
            isSignedIn: (_) => true,
            child: const SizedBox.shrink(),
          ),
        ),
      );

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      expect(usage.resumeRefreshes, localForkBuild ? 0 : 1);
    });

    testWidgets('Tasks page ${localForkBuild ? 'skips' : 'keeps'} task-integration load and stays usable',
        (tester) async {
      PlatformManager.initializeForLocalHarness();
      SharedPreferences.setMockInitialValues({});
      await SharedPreferencesUtil.init();

      final actionItems = ActionItemsProvider(
        getActionItems: ({
          limit = 50,
          offset = 0,
          completed,
          conversationId,
          startDate,
          endDate,
          dueStartDate,
          dueEndDate,
        }) async =>
            const ActionItemsResponse(actionItems: [], hasMore: false),
      );
      addTearDown(actionItems.dispose);
      final integrations = _CountingTaskIntegrationProvider();
      addTearDown(integrations.dispose);
      final goals = GoalsProvider();
      addTearDown(goals.dispose);
      await actionItems.ensureLoaded();

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en')],
          home: MultiProvider(
            providers: [
              ChangeNotifierProvider<ActionItemsProvider>.value(value: actionItems),
              ChangeNotifierProvider<GoalsProvider>.value(value: goals),
              ChangeNotifierProvider<TaskIntegrationProvider>.value(value: integrations),
            ],
            child: ActionItemsPage(localForkBuild: localForkBuild),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(integrations.loads, localForkBuild ? 0 : 1);
      expect(find.byKey(const ValueKey('omi.action_items.empty')), findsOneWidget);

      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(integrations.loads, localForkBuild ? 0 : 1, reason: 'the initial load must not retry or loop');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }
}
