/// Default wake phrase for the local (小蜗) build. The zipformer KWS model uses
/// tone-marked pinyin units, so the display name and its tokens are separate.
const String kDefaultWakeWordDisplay = '小蜗助手';
const String kDefaultWakeWordTokens = 'x iǎo w ō zh ù sh ǒu';

/// Ready-made phrases with their pinyin tokens. Tokens are the model's
/// initial/final units, e.g. 小蜗 = `x` + `iǎo` + `w` + `ō`.
const Map<String, String> kWakeWordPresets = {
  '小蜗助手': 'x iǎo w ō zh ù sh ǒu',
  '小蜗': 'x iǎo w ō',
  '小蜗同学': 'x iǎo w ō t óng x ué',
  '开始收音': 'k āi sh ǐ sh ōu y īn',
};

String _sanitize(String value) => value.replaceAll(RegExp(r'[\r\n@]'), ' ').trim();

/// One `keywords.txt` line: `pinyin tokens @display name`.
String buildKwsKeywords({required String display, required String tokens}) {
  final name = _sanitize(display);
  final units = _sanitize(tokens).split(RegExp(r'\s+')).where((t) => t.isNotEmpty).join(' ');
  if (name.isEmpty || units.isEmpty) {
    throw ArgumentError('wake word display and tokens must not be empty');
  }
  return '$units @$name\n';
}

/// True when every token in [tokens] exists in the downloaded model's tokens.txt
/// (used to reject custom phrases the spotter could never match).
bool kwsTokensSupport(Set<String> modelTokens, String tokens) {
  if (modelTokens.isEmpty) return true;
  for (final token in tokens.split(RegExp(r'\s+')).where((t) => t.isNotEmpty)) {
    if (!modelTokens.contains(token)) return false;
  }
  return true;
}
