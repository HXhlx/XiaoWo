import 'package:flutter_test/flutter_test.dart';

import 'package:omi/utils/audio/audio_timeline_mapper.dart';

void main() {
  // Vectors mirrored from backend tests/unit/test_conversation_playback_artifact.py:
  //   started_at = 990.0; part A: chunk ts 1000.0, 10.0s; part B: chunk ts 1200.0, 5.0s
  //   spans: A {wall 10.0, artifact 0.0, len 10.0}, B {wall 210.0, artifact 10.0, len 5.0}
  final spans = [
    const ConversationAudioSpan(fileId: 'A', wallOffset: 10.0, artifactOffset: 0.0, len: 10.0),
    const ConversationAudioSpan(fileId: 'B', wallOffset: 210.0, artifactOffset: 10.0, len: 5.0),
  ];
  final mapper = AudioTimelineMapper(spans);

  group('AudioTimelineMapper', () {
    test('durations match the backend stamp', () {
      expect(mapper.capturedDuration, 15.0);
      expect(mapper.wallDuration, 215.0);
    });

    test('wallToArtifact inside spans is exact arithmetic', () {
      expect(mapper.wallToArtifact(10.0), 0.0);
      expect(mapper.wallToArtifact(15.0), 5.0);
      expect(mapper.wallToArtifact(20.0), 10.0); // end of A == start of B in artifact time
      expect(mapper.wallToArtifact(212.5), 12.5);
      expect(mapper.wallToArtifact(215.0), 15.0);
    });

    test('wallToArtifact in a collapsed gap snaps to the next span', () {
      expect(mapper.wallToArtifact(100.0), 10.0);
      expect(mapper.wallToArtifact(209.9), 10.0);
    });

    test('wallToArtifactStrict returns null in collapsed gaps (#4471)', () {
      expect(mapper.wallToArtifactStrict(100.0), isNull);
      expect(mapper.wallToArtifactStrict(209.9), isNull);
      expect(mapper.wallToArtifactStrict(0.0), isNull);
      expect(mapper.wallToArtifactStrict(999.0), isNull);
    });

    test('wallToArtifactStrict maps inside spans without snapping', () {
      expect(mapper.wallToArtifactStrict(10.0), 0.0);
      expect(mapper.wallToArtifactStrict(15.0), 5.0);
      expect(mapper.wallToArtifactStrict(19.9), closeTo(9.9, 1e-9));
      expect(mapper.wallToArtifactStrict(20.0), isNull); // half-open end of A
      expect(mapper.wallToArtifactStrict(212.5), 12.5);
    });

    test('wallToArtifactStrictInclusive includes span wallEnd for stop-at-end', () {
      expect(mapper.wallToArtifactStrictInclusive(20.0), 10.0);
      expect(mapper.wallToArtifactStrictInclusive(215.0), 15.0);
      expect(mapper.wallToArtifactStrictInclusive(100.0), isNull);
    });

    test('reporter-shaped gap: 701s snaps under scrubber but is unavailable for segment tap', () {
      // Span A ends at wall 700; span B starts at 723 (~22s gap, matching #4471 shape).
      final reporter = AudioTimelineMapper(const [
        ConversationAudioSpan(fileId: 'A', wallOffset: 690.0, artifactOffset: 0.0, len: 10.0),
        ConversationAudioSpan(fileId: 'B', wallOffset: 723.0, artifactOffset: 10.0, len: 14.0),
      ]);
      expect(reporter.wallToArtifact(701.0), 10.0); // scrubber snap into B @ 12:03
      expect(reporter.wallToArtifactStrict(701.0), isNull); // segment tap must not snap
      expect(reporter.wallToArtifactStrict(723.0), 10.0);
      expect(reporter.wallToArtifactStrictInclusive(737.0), 24.0);
    });

    test('wallToArtifact clamps outside the timeline', () {
      expect(mapper.wallToArtifact(0.0), 0.0);
      expect(mapper.wallToArtifact(-5.0), 0.0);
      expect(mapper.wallToArtifact(999.0), 15.0);
    });

    test('artifactToWall round-trips positions inside spans', () {
      for (final wall in [10.0, 15.0, 19.9, 210.0, 212.5, 215.0]) {
        expect(mapper.artifactToWall(mapper.wallToArtifact(wall)), closeTo(wall, 1e-9));
      }
    });

    test('artifactToWall maps the artifact seam to the second span start', () {
      expect(mapper.artifactToWall(10.0), 210.0);
      expect(mapper.artifactToWall(12.5), 212.5);
    });

    test('gapRangesWall exposes the collapsed gap for scrubber shading', () {
      expect(mapper.gapRangesWall, [(20.0, 210.0)]);
    });

    test('unsorted span input is sorted on construction', () {
      final shuffled = AudioTimelineMapper([spans[1], spans[0]]);
      expect(shuffled.wallToArtifact(212.5), 12.5);
      expect(shuffled.capturedDuration, 15.0);
    });

    test('empty spans are inert', () {
      final empty = AudioTimelineMapper(const []);
      expect(empty.isEmpty, isTrue);
      expect(empty.capturedDuration, 0);
      expect(empty.wallDuration, 0);
      expect(empty.wallToArtifact(5.0), 0);
      expect(empty.artifactToWall(5.0), 0);
      expect(empty.gapRangesWall, isEmpty);
    });

    test('fromJson parses the backend span shape', () {
      final span = ConversationAudioSpan.fromJson(const {
        'file_id': 'A',
        'wall_offset': 10.0,
        'artifact_offset': 0,
        'len': 10.0,
      });
      expect(span.fileId, 'A');
      expect(span.wallOffset, 10.0);
      expect(span.artifactOffset, 0.0);
      expect(span.len, 10.0);
    });

    test('ondevice dense spans now sit where their audio does (D-B13-1/-2)', () {
      // The M10 fix emits each kept row's wall_offset at its cumulative PCM
      // second (== artifact_offset), so a transcript line that produced that
      // row maps strictly to its own second. The brief's five B13 rows:
      //   G2a seg start 30 -> 30; seg 369 start 84.08 -> 84.08;
      //   G2b seg 30 -> 30; G2d seg 119.6 -> 119.6; G2c seg 30.001 -> 30.001.
      final g2a = AudioTimelineMapper(const [
        ConversationAudioSpan(fileId: 'A', wallOffset: 0.0, artifactOffset: 0.0, len: 59.68),
        ConversationAudioSpan(fileId: 'B', wallOffset: 59.68, artifactOffset: 59.68, len: 24.4),
        ConversationAudioSpan(fileId: 'C', wallOffset: 84.08, artifactOffset: 84.08, len: 60.0),
        ConversationAudioSpan(fileId: 'D', wallOffset: 144.08, artifactOffset: 144.08, len: 3.22),
        ConversationAudioSpan(fileId: 'E', wallOffset: 147.3, artifactOffset: 147.3, len: 19.34),
      ]);
      expect(g2a.wallToArtifactStrict(30.0), closeTo(30.0, 1e-9));
      expect(g2a.wallToArtifactStrict(84.08), closeTo(84.08, 1e-9));

      // G2c: span 0 is 33.52s; a line whose audio sits at 30.001 maps to 30.001,
      // not null (the old write-time wall put span0 at 33.05, leaving 30.001 in
      // a collapsed gap).
      final g2c = AudioTimelineMapper(const [
        ConversationAudioSpan(fileId: 'A', wallOffset: 0.0, artifactOffset: 0.0, len: 33.52),
        ConversationAudioSpan(fileId: 'B', wallOffset: 33.52, artifactOffset: 33.52, len: 58.24),
        ConversationAudioSpan(fileId: 'C', wallOffset: 91.76, artifactOffset: 91.76, len: 3.6),
      ]);
      expect(g2c.wallToArtifactStrict(30.001), closeTo(30.001, 1e-9));
      expect(g2c.wallToArtifact(30.001), closeTo(30.001, 1e-9));
    });
  });
}
