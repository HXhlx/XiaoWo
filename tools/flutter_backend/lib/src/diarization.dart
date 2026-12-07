import 'conversation.dart';
import 'provider_surfaces.dart';

/// Wire label for a diarization cluster index (`SPEAKER_00`, `SPEAKER_01`,
/// ...), matching the 小蜗 transcript convention the clients already render.
String speakerLabel(int speaker) => 'SPEAKER_${speaker.toString().padLeft(2, '0')}';

/// Assigns a diarization speaker to every transcript segment: the span with
/// the longest overlap in time wins. Segments with no overlapping span keep
/// the speaker they already carry (the live path tags everything
/// `SPEAKER_00`), so a gap in the diarization never erases a label.
///
/// Returns one label per input segment, in order. Pure — the caller decides
/// what to do with an all-`SPEAKER_00` result (nothing to relabel).
List<String> matchSpeakers(List<TranscriptSegment> segments, List<DiarSpan> spans) {
  if (spans.isEmpty) return [for (final s in segments) s.speaker];
    return [
    for (final s in segments) _speakerOf(s, spans) ?? s.speaker,
  ];
}

String? _speakerOf(TranscriptSegment s, List<DiarSpan> spans) {
  // Only a positive overlap counts: touching edges or a gap is "no span".
  var best = 0.0;
  int? speaker;
  for (final span in spans) {
    final overlap = _overlap(s.start, s.end, span.start, span.end);
    if (overlap > best) {
      best = overlap;
      speaker = span.speaker;
    }
  }
  return speaker == null ? null : speakerLabel(speaker);
}

double _overlap(double aStart, double aEnd, double bStart, double bEnd) {
  final start = aStart > bStart ? aStart : bStart;
  final end = aEnd < bEnd ? aEnd : bEnd;
  final length = end - start;
  return length > 0 ? length : 0;
}
