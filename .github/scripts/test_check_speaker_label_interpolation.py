import unittest

from check_speaker_label_interpolation import regressions


class SpeakerPresentationRatchetTest(unittest.TestCase):
    def test_dart_interpolations(self):
        for source in [
            'Text("Speaker ${segment.speakerId}")',
            "Text('Speaker $speakerId')",
            'Text("${rawForTransport(segment)}")',
            'label = "${segment.speakerId}: $text"',
        ]:
            with self.subTest(source=source):
                self.assertTrue(regressions('app/lib/widgets/transcript.dart', '', source))

    def test_dart_display_helpers_stay_legal(self):
        for source in [
            'Text(names.forSegment(segment))',
            'Text(SpeakerNames.label(segment))',
            'Text(diarizationLabel(segment))',
        ]:
            with self.subTest(source=source):
                self.assertFalse(regressions('app/lib/widgets/transcript.dart', '', source))

    def test_baseline_is_fingerprinted(self):
        old = 'Text("Speaker ${segment.speakerId}")'
        self.assertFalse(regressions('app/lib/widgets/transcript.dart', old, old))
        self.assertFalse(regressions('app/lib/widgets/transcript.dart', old, 'Text(names.forSegment(segment))'))
        self.assertTrue(regressions('app/lib/widgets/transcript.dart', old, 'Text("Speaker ${rawForTransport(segment)}")'))

    def test_authority_tests_and_generated_files(self):
        for path in [
            'app/lib/ui/format/speaker_names.dart',
            'app/test/widgets/transcript_test.dart',
            'app/lib/backend/schema/gen/conversation_wire.g.dart',
        ]:
            with self.subTest(path=path):
                self.assertFalse(regressions(path, '', 'Text("Speaker ${segment.speakerId}")'))

    def test_non_flutter_paths_are_ignored(self):
        self.assertFalse(regressions('scripts/report.py', '', 'x = f"Speaker {speaker_id}"'))
        self.assertFalse(regressions('desktop/macos/Desktop/Sources/Transcript.swift', '', 'Text("Speaker \\(segment.speakerId)")'))


if __name__ == '__main__':
    unittest.main()
