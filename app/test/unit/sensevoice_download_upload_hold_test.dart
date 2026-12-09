import 'package:flutter_test/flutter_test.dart';

import 'package:omi/local_backend/on_device_models.dart' show SenseVoiceDownload;
import 'package:omi/services/wals/recording_transfer_coordinator.dart';

// B3 D-B3-1: while the shared SenseVoice model downloads, the uploader must not
// drain waiting recordings (the backend ASR chain would fall to whisper and
// hallucinate). The upload gate in `SyncProvider` reads `SenseVoiceDownload`,
// which both download entry points set around their fetch. This pins the
// coordinator behaviour that gate feeds: no drain while true, drain once false.
void main() {
  tearDown(() => SenseVoiceDownload.inProgress = false);

  test('automatic upload waits while SenseVoice downloads and drains when it lands', () async {
    var drains = 0;
    final coordinator = RecordingTransferCoordinator(
      reconcile: () async {},
      discover: () async {},
      refreshPending: () async {},
      drain: () async {
        drains++;
        return const RecordingTransferDrainResult.skipped();
      },
      // Same shape the provider wires: cloud upload remains off during the fetch.
      autoUploadEnabled: () => !SenseVoiceDownload.inProgress,
    );
    addTearDown(coordinator.dispose);

    SenseVoiceDownload.inProgress = true;
    await coordinator.wake(WakeTrigger.foregrounded);
    expect(drains, 0, reason: 'no automatic drain while the model is downloading');

    SenseVoiceDownload.inProgress = false;
    await coordinator.wake(WakeTrigger.foregrounded);
    expect(drains, 1, reason: 'waiting recordings drain once the model is on disk');
  });

  test('a manual Sync (userRetry) still uploads while SenseVoice downloads', () async {
    var drains = 0;
    final coordinator = RecordingTransferCoordinator(
      reconcile: () async {},
      discover: () async {},
      refreshPending: () async {},
      drain: () async {
        drains++;
        return const RecordingTransferDrainResult.skipped();
      },
      autoUploadEnabled: () => !SenseVoiceDownload.inProgress,
    );
    addTearDown(coordinator.dispose);

    SenseVoiceDownload.inProgress = true;
    await coordinator.wake(WakeTrigger.userRetry);
    expect(drains, 1, reason: 'an explicit user Sync bypasses the automatic gate');
  });
}
