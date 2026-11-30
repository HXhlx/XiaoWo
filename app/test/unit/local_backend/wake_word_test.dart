import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/wake_word.dart';

void main() {
  test('default wake word is 小蜗助手', () {
    expect(kDefaultWakeWordDisplay, '小蜗助手');
    expect(
      buildKwsKeywords(display: kDefaultWakeWordDisplay, tokens: kDefaultWakeWordTokens),
      'x iǎo w ō zh ù sh ǒu @小蜗助手\n',
    );
  });

  test('buildKwsKeywords strips newlines and @ from both parts', () {
    expect(
      buildKwsKeywords(display: ' 小蜗\n助手@ ', tokens: 'x  iǎo\nw ō@'),
      'x iǎo w ō @小蜗 助手\n',
    );
  });

  test('buildKwsKeywords rejects empty parts', () {
    expect(() => buildKwsKeywords(display: ' ', tokens: 'x'), throwsArgumentError);
    expect(() => buildKwsKeywords(display: '小蜗', tokens: '  '), throwsArgumentError);
  });

  test('kwsTokensSupport checks every token', () {
    const set = {'x', 'iǎo', 'w', 'ō', 'zh', 'ù'};
    expect(kwsTokensSupport(set, 'x iǎo w ō'), isTrue);
    expect(kwsTokensSupport(set, 'x iǎo q'), isFalse);
  });

  test('presets carry tokens for every display', () {
    expect(kWakeWordPresets['小蜗助手'], 'x iǎo w ō zh ù sh ǒu');
    expect(kWakeWordPresets.keys, containsAll(['小蜗', '小蜗同学', '开始收音']));
    for (final entry in kWakeWordPresets.entries) {
      expect(entry.value.trim(), isNotEmpty);
    }
  });
}
