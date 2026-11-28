/** Languages offered for a generation, as BCP 47 tags. The server accepts any tag; these are the common ones. */
export const GENERATION_LANGUAGES = [
  'en',
  'es',
  'fr',
  'de',
  'pt',
  'it',
  'nl',
  'tr',
  'id',
  'ar',
  'hi',
  'ja',
  'ko',
  'zh',
] as const

/** A tag's name in its own language ("Français"), so it is recognized whatever the interface says. */
export function languageName(tag: string): string {
  try {
    return new Intl.DisplayNames([tag], { type: 'language', languageDisplay: 'dialect' }).of(tag) ?? tag
  } catch {
    return tag
  }
}
