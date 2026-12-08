import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('audio retention day window migration (owner decision 2026-12-08)', () {
    test('a brand-new install defaults to 7 days', () async {
      SharedPreferences.setMockInitialValues({});
      await SharedPreferencesUtil.init();

      await SharedPreferencesUtil().migrateLocalAudioRetentionDays();

      expect(SharedPreferencesUtil().localAudioRetentionDays, 7);
      expect(SharedPreferencesUtil.localAudioRetentionDaysMin, 1);
      expect(SharedPreferencesUtil.localAudioRetentionDaysMax, 30);
    });

    test('an install that chose "Always" moves to the 30-day ceiling', () async {
      SharedPreferences.setMockInitialValues({'onboardingCompleted': true, 'unlimitedLocalStorageEnabled': true});
      await SharedPreferencesUtil.init();

      await SharedPreferencesUtil().migrateLocalAudioRetentionDays();

      expect(SharedPreferencesUtil().localAudioRetentionDays, 30,
          reason: '"Always" would exceed the 30-day ceiling, so upgrade moves it to 30');
    });

    test('an install that chose "Last 7 days" stays on 7', () async {
      SharedPreferences.setMockInitialValues({'onboardingCompleted': true, 'localAudioRetention': 'recent'});
      await SharedPreferencesUtil.init();

      await SharedPreferencesUtil().migrateLocalAudioRetentionDays();

      expect(SharedPreferencesUtil().localAudioRetentionDays, 7);
    });

    test('an Auto-Remove install keeps its own day count, clamped to 1-30', () async {
      SharedPreferences.setMockInitialValues({
        'onboardingCompleted': true,
        'autoRemoveSyncedCopies': true,
        'autoRemoveSyncedCopiesDays': 14,
      });
      await SharedPreferencesUtil.init();

      await SharedPreferencesUtil().migrateLocalAudioRetentionDays();

      expect(SharedPreferencesUtil().localAudioRetentionDays, 14);
    });

    test('an Auto-Remove day count over 30 clamps to 30', () async {
      SharedPreferences.setMockInitialValues({
        'onboardingCompleted': true,
        'autoRemoveSyncedCopies': true,
        'autoRemoveSyncedCopiesDays': 90,
      });
      await SharedPreferencesUtil.init();

      await SharedPreferencesUtil().migrateLocalAudioRetentionDays();

      expect(SharedPreferencesUtil().localAudioRetentionDays, 30);
    });

    test('an install with Auto-Remove off kept audio until deleted: it moves to 30 days', () async {
      SharedPreferences.setMockInitialValues({'onboardingCompleted': true, 'autoRemoveSyncedCopies': false});
      await SharedPreferencesUtil.init();

      await SharedPreferencesUtil().migrateLocalAudioRetentionDays();

      expect(SharedPreferencesUtil().localAudioRetentionDays, 30);
    });

    test('the getter clamps an out-of-range stored value instead of trusting it', () async {
      SharedPreferences.setMockInitialValues({'localAudioRetentionDays': 999});
      await SharedPreferencesUtil.init();

      expect(SharedPreferencesUtil().localAudioRetentionDays, 30);
      SharedPreferencesUtil().localAudioRetentionDays = 0;
      expect(SharedPreferencesUtil().localAudioRetentionDays, 1);
    });

    test('migration runs once; a later user change survives relaunch', () async {
      SharedPreferences.setMockInitialValues({'onboardingCompleted': true, 'unlimitedLocalStorageEnabled': true});
      await SharedPreferencesUtil.init();
      await SharedPreferencesUtil().migrateLocalAudioRetentionDays();
      expect(SharedPreferencesUtil().localAudioRetentionDays, 30);

      SharedPreferencesUtil().localAudioRetentionDays = 14;
      // Launch 2: the marker stops a re-derive from the old keys, which would
      // otherwise move the user's 14 back to 30.
      await SharedPreferencesUtil.reload();
      await SharedPreferencesUtil().migrateLocalAudioRetentionDays();

      expect(SharedPreferencesUtil().localAudioRetentionDays, 14);
    });

    test('an explicit day window is never overwritten by the migration', () async {
      SharedPreferences.setMockInitialValues({
        'onboardingCompleted': true,
        'localAudioRetentionDays': 14,
        'unlimitedLocalStorageEnabled': true,
      });
      await SharedPreferencesUtil.init();

      await SharedPreferencesUtil().migrateLocalAudioRetentionDays();

      expect(SharedPreferencesUtil().localAudioRetentionDays, 14);
    });
  });
}
