import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/env/local_fork.dart' as fork;
import 'package:omi/services/wals/recording_transfer_coordinator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('fresh install: local fork is private, upstream keeps its historical default', () {
    // localFork is a compile-time constant, so both branches are checked
    // through the pure helper rather than by rebuilding the app in a test.
    expect(fork.autoSyncOfflineRecordingsDefault(localFork: true), isFalse);
    expect(fork.autoSyncOfflineRecordingsDefault(localFork: false), isTrue);
  });

  for (final value in [true, false]) {
    test('explicit auto-sync $value is preserved across a reload', () async {
      SharedPreferences.setMockInitialValues({
        'autoSyncOfflineRecordings': value,
      });
      await SharedPreferencesUtil.init();
      expect(SharedPreferencesUtil().autoSyncOfflineRecordings, value);
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(prefs.getBool('autoSyncOfflineRecordings'), value);
    });
  }

  test('absent preference falls back to the build default', () async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    // Follow the real compile-time define instead of assuming upstream.
    expect(
      SharedPreferencesUtil().autoSyncOfflineRecordings,
      fork.autoSyncOfflineRecordingsDefault(localFork: fork.localFork),
    );
  });

  test('auto-sync off keeps offline recordings out of the upload queue, explicit retry still works', () async {
    SharedPreferences.setMockInitialValues({
      'autoSyncOfflineRecordings': false,
    });
    await SharedPreferencesUtil.init();
    var drains = 0;
    final coordinator = RecordingTransferCoordinator(
      reconcile: () async {},
      discover: () async {},
      refreshPending: () async {},
      drain: () {
        drains++;
        return Future.value(const RecordingTransferDrainResult.skipped());
      },
      hasAcceptedJobs: () => false,
      autoUploadEnabled: () => SharedPreferencesUtil().autoSyncOfflineRecordings,
    );
    addTearDown(coordinator.dispose);
    await coordinator.wake(WakeTrigger.startup);
    await coordinator.wake(WakeTrigger.connectivityRestored);
    expect(
      drains,
      0,
      reason: 'automatic wakes must not upload when auto-sync is off',
    );
    await coordinator.wake(WakeTrigger.userRetry);
    expect(drains, 1, reason: 'an explicit user retry still uploads');
  });
}
