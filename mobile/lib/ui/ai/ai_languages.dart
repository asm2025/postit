/// Languages offered for a generation, as BCP 47 tags. The server accepts any tag; these are the common ones.
const generationLanguages = ['en', 'es', 'fr', 'de', 'pt', 'it', 'nl', 'tr', 'id', 'ar', 'hi', 'ja', 'ko', 'zh'];

const _labels = {
  'en': 'English',
  'es': 'Español',
  'fr': 'Français',
  'de': 'Deutsch',
  'pt': 'Português',
  'it': 'Italiano',
  'nl': 'Nederlands',
  'tr': 'Türkçe',
  'id': 'Bahasa Indonesia',
  'ar': 'العربية',
  'hi': 'हिन्दी',
  'ja': '日本語',
  'ko': '한국어',
  'zh': '中文',
};

/// A tag's name in its own language, so it is recognized whatever the interface says.
String generationLanguageLabel(String tag) => _labels[tag] ?? tag;
