/// Native names for the languages the picker offers. The stored value is the
/// language code; the picker shows the name a speaker of that language expects
/// to see (简体中文, English, 日本語 …) instead of the server's English label.
const Map<String, String> _nativeNames = {
  'en': 'English',
  'en-US': 'English (US)',
  'en-GB': 'English (UK)',
  'en-AU': 'English (Australia)',
  'en-NZ': 'English (New Zealand)',
  'en-IN': 'English (India)',
  'es': 'Español',
  'es-419': 'Español (Latinoamérica)',
  'zh': '简体中文',
  'zh-CN': '简体中文（中国大陆）',
  'zh-Hans': '简体中文（简体）',
  'zh-TW': '繁體中文（台灣）',
  'zh-Hant': '繁體中文',
  'zh-HK': '繁體中文（香港）',
  'hi': 'हिन्दी',
  'pt': 'Português',
  'pt-BR': 'Português (Brasil)',
  'pt-PT': 'Português (Portugal)',
  'ru': 'Русский',
  'ja': '日本語',
  'de': 'Deutsch',
  'ar': 'العربية',
  'be': 'Беларуская',
  'bn': 'বাংলা',
  'bs': 'Bosanski',
  'bg': 'Български',
  'ca': 'Català',
  'hr': 'Hrvatski',
  'cs': 'Čeština',
  'da': 'Dansk',
  'da-DK': 'Dansk (Danmark)',
  'nl': 'Nederlands',
  'nl-BE': 'Vlaams',
  'et': 'Eesti',
  'fi': 'Suomi',
  'fr': 'Français',
  'fr-CA': 'Français (Canada)',
  'de-CH': 'Deutsch (Schweiz)',
  'el': 'Ελληνικά',
  'he': 'עברית',
  'hu': 'Magyar',
  'id': 'Bahasa Indonesia',
  'it': 'Italiano',
  'kn': 'ಕನ್ನಡ',
  'ko': '한국어',
  'ko-KR': '한국어 (대한민국)',
  'lv': 'Latviešu',
  'lt': 'Lietuvių',
  'mk': 'Македонски',
  'ms': 'Bahasa Melayu',
  'mr': 'मराठी',
  'no': 'Norsk',
  'fa': 'فارسی',
  'pa': 'ਪੰਜਾਬੀ',
  'pl': 'Polski',
  'ro': 'Română',
  'sr': 'Српски',
  'sk': 'Slovenčina',
  'sl': 'Slovenščina',
  'sv': 'Svenska',
  'sv-SE': 'Svenska (Sverige)',
  'tl': 'Tagalog',
  'ta': 'தமிழ்',
  'te': 'తెలుగు',
  'th': 'ไทย',
  'th-TH': 'ไทย (ประเทศไทย)',
  'tr': 'Türkçe',
  'uk': 'Українська',
  'ur': 'اردو',
  'vi': 'Tiếng Việt',
};

/// The native name for [code], or [fallback] (the list's own label) when the
/// code is unknown, or [code] when there is no label either.
String nativeLanguageName(String code, {String? fallback}) {
  final trimmed = code.trim();
  final exact = _nativeNames[trimmed];
  if (exact != null) return exact;
  final base = trimmed.split(RegExp(r'[-_]')).first.toLowerCase();
  final baseName = _nativeNames[base];
  if (baseName != null && base != 'zh') return baseName;
  if (fallback != null && fallback.trim().isNotEmpty) return fallback.trim();
  return trimmed;
}
