import 'package:flutter/foundation.dart';

import 'package:omi/local_backend/owner_voiceprint.dart';

typedef StartMic = Future<void> Function(void Function(Uint8List pcm) onPcm);
typedef ComputeVoiceprint = Future<OwnerVoiceprint> Function(List<Uint8List> samples);

/// Recording state for the owner-voiceprint flow: three read-aloud prompts,
/// each accepted only when it clears the minimum length, then one embedding
/// computed over all of them. The capture seam keeps widget tests hermetic.
class OwnerVoiceprintController extends ChangeNotifier {
  OwnerVoiceprintController({
    required this.startMic,
    required this.stopMic,
    ComputeVoiceprint? compute,
    this.minSampleSeconds = 5,
    this.maxSampleSeconds = 15,
  }) : compute = compute ?? computeOwnerVoiceprint;

  final StartMic startMic;
  final void Function() stopMic;
  final ComputeVoiceprint compute;
  final int minSampleSeconds;
  final int maxSampleSeconds;

  static const int promptCount = 3;

  final List<Uint8List> samples = [];
  final List<Uint8List> _chunks = [];
  int promptIndex = 0;
  bool recording = false;
  bool saving = false;
  String? error;

  Future<void> startRecording() async {
    if (recording || promptIndex >= promptCount) return;
    error = null;
    _chunks.clear();
    recording = true;
    notifyListeners();
    try {
      await startMic((pcm) {
        if (recording) _chunks.add(pcm);
      });
    } catch (e) {
      recording = false;
      error = e.toString();
      notifyListeners();
    }
  }

  Future<void> stopRecording() async {
    if (!recording) return;
    recording = false;
    stopMic();
    final bytes = _chunks.fold<int>(0, (sum, c) => sum + c.length);
    final minimum = 16000 * 2 * minSampleSeconds;
    if (bytes < minimum) {
      error = 'too_short';
      notifyListeners();
      return;
    }
    samples.add(Uint8List.fromList([for (final c in _chunks) ...c]));
    if (promptIndex < promptCount - 1) promptIndex++;
    notifyListeners();
  }

  Future<OwnerVoiceprint?> finish() async {
    if (samples.length < promptCount) {
      error = 'incomplete';
      notifyListeners();
      return null;
    }
    saving = true;
    error = null;
    notifyListeners();
    try {
      return await compute(List<Uint8List>.unmodifiable(samples));
    } catch (e) {
      error = e.toString();
      return null;
    } finally {
      saving = false;
      notifyListeners();
    }
  }

  void reset() {
    samples.clear();
    _chunks.clear();
    promptIndex = 0;
    recording = false;
    saving = false;
    error = null;
    notifyListeners();
  }
}