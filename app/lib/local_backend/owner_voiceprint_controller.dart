import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'package:omi/local_backend/owner_voiceprint.dart';

typedef StartMic = Future<void> Function(void Function(Uint8List pcm) onPcm);
typedef ComputeVoiceprint = Future<OwnerVoiceprint> Function(List<Uint8List> samples);

/// Recording state for the owner-voiceprint flow: three read-aloud prompts,
/// each accepted only when it clears the minimum length, then one embedding
/// computed over all of them. The capture seam keeps widget tests hermetic.
///
/// A take ends exactly once: the reader stops it, the wall clock reaches
/// [maxSampleSeconds], or the page leaves. Only real PCM counts towards the
/// minimum — the clock never stands in for audio — and a take that carried no
/// sound at all is told apart from one that was merely short.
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

  /// The capture format the enrolment expects: 16 kHz mono PCM16.
  static const int sampleRate = 16000;
  static const int bytesPerSecond = sampleRate * 2;

  /// The stable codes the UI renders. An exception never reaches the reader.
  static const String errorNoAudio = 'no_audio';
  static const String errorTooShort = 'too_short';
  static const String errorRecordingFailed = 'recording_failed';
  static const String errorIncomplete = 'incomplete';
  static const String errorComputeFailed = 'compute_failed';

  /// The codes a mic source reports for a refused permission and a busy mic.
  static const Set<String> startErrorCodes = {'permission_denied', 'mic_busy'};

  final List<Uint8List> samples = [];
  int promptIndex = 0;
  bool recording = false;
  bool saving = false;
  String? error;

  final BytesBuilder _pcm = BytesBuilder();
  int _announcedAt = 0;
  int _take = 0;
  Timer? _timeout;
  bool _disposed = false;

  /// Whole seconds of real PCM in the current take. Only bytes the source
  /// delivered move it; the clock never does.
  int get recordedSeconds => _pcm.length ~/ bytesPerSecond;

  int get _minimumBytes => bytesPerSecond * minSampleSeconds;
  int get _maximumBytes => bytesPerSecond * maxSampleSeconds;

  Future<void> startRecording() async {
    if (_disposed || recording || samples.length >= promptCount) return;
    error = null;
    _pcm.clear();
    _announcedAt = 0;
    final take = ++_take;
    recording = true;
    _notify();
    try {
      await startMic((pcm) {
        if (_disposed || !recording || _take != take) return;
        _accept(pcm);
      });
    } catch (e) {
      if (_disposed || !recording || _take != take) return;
      _endTake();
      error = _startErrorCode(e);
      _notify();
      return;
    }
    // The take may have ended while the source was starting: it was released
    // then, and a newer take may own the source now.
    if (_disposed || !recording || _take != take) return;
    // The clock runs on the take, not on the start.
    _armTimeout(take);
  }

  Future<void> stopRecording() async {
    if (!recording) return;
    // The take is read before the source is released: a source that frees its
    // listener synchronously can still deliver a last packet on the way out.
    final bytes = _pcm.takeBytes();
    _endTake();
    if (bytes.isEmpty || bytes.every((v) => v == 0)) {
      error = errorNoAudio;
      _notify();
      return;
    }
    if (bytes.length < _minimumBytes) {
      error = errorTooShort;
      _notify();
      return;
    }
    samples.add(bytes);
    if (promptIndex < promptCount - 1) promptIndex++;
    error = null;
    _notify();
  }

  /// Ends the take without taking it: the source is released, the display is
  /// zeroed and the sentence stays open. The takes already taken stay.
  void cancelRecording() {
    if (!recording) return;
    _endTake();
    _notify();
  }

  Future<OwnerVoiceprint?> finish() async {
    if (saving) return null;
    if (samples.length < promptCount) {
      error = errorIncomplete;
      _notify();
      return null;
    }
    saving = true;
    error = null;
    _notify();
    try {
      return await compute(List<Uint8List>.unmodifiable(samples));
    } catch (_) {
      // The raw failure never reaches the reader: it can carry a path or a
      // model message. The takes stay, so the embedding can be tried again.
      error = errorComputeFailed;
      return null;
    } finally {
      saving = false;
      _notify();
    }
  }

  void reset() {
    _endTake();
    samples.clear();
    promptIndex = 0;
    saving = false;
    error = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _endTake();
    samples.clear();
    super.dispose();
  }

  /// Keeps only real PCM, capped at the longest take the contract allows.
  void _accept(Uint8List pcm) {
    if (pcm.isEmpty) return;
    final room = _maximumBytes - _pcm.length;
    if (room <= 0) return;
    _pcm.add(pcm.length <= room ? pcm : Uint8List.sublistView(pcm, 0, room));
    final seconds = _pcm.length ~/ bytesPerSecond;
    if (seconds == _announcedAt) return;
    _announcedAt = seconds;
    _notify();
  }

  void _armTimeout(int take) {
    _cancelTimeout();
    _timeout = Timer(Duration(seconds: maxSampleSeconds), () {
      if (_disposed || !recording || _take != take) return;
      unawaited(stopRecording());
    });
  }

  void _cancelTimeout() {
    _timeout?.cancel();
    _timeout = null;
  }

  /// Ends the take: the clock dies, the source is released once and the
  /// accumulated PCM is dropped. A source that is still starting is stopped
  /// too — it can be stopped while its own start is pending.
  void _endTake() {
    if (!recording) return;
    recording = false;
    _cancelTimeout();
    _pcm.clear();
    stopMic();
  }

  /// The code the UI shows for a start that failed. An unknown failure stays
  /// [errorRecordingFailed].
  String _startErrorCode(Object failure) {
    if (failure is StateError) {
      final message = failure.message;
      if (startErrorCodes.contains(message)) return message;
    }
    return errorRecordingFailed;
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }
}
