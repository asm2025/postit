import type { components } from '@/api/schema'

export type ColumnMap = components['schemas']['ColumnMap']
export type ImportOptions = components['schemas']['ImportOptions']

/** The contact fields a column can fill, in the order the mapper lists them. */
export const SINGLE_FIELDS = [
  'email',
  'consent_source',
  'consent_at',
  'first_name',
  'last_name',
  'locale',
  'tags',
] as const
export type SingleField = (typeof SINGLE_FIELDS)[number]
export const REQUIRED_FIELDS: readonly SingleField[] = ['email', 'consent_source']

/** What a header's text is matched on: lower case, letters and digits only, so `E-Mail` and `e_mail` agree. */
const squash = (header: string) => header.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '')

const GUESSES: Record<SingleField, RegExp> = {
  email: /^(e?mail|emailaddress|emailaddr)$/,
  consent_at:
    /^(consent|optin|agreed|subscribed)(date|at|time|on)$|^(date|time)(of)?(consent|optin|agreed)$|^consentat$/,
  consent_source: /^(consent|optin)(source|from|where|via)?$|^source$|^(consent|optin)(source)$/,
  first_name: /^(first|given)(name)?$|^fname$/,
  last_name: /^(last|family|sur)(name)?$|^lname$/,
  locale: /^(locale|language|lang)$/,
  tags: /^(tags?|labels?|segments?)$/,
}

/** Guesses which header fills each field from the header names, case-insensitively; a header serves one field. */
export function guessColumnMap(headers: readonly string[]): ColumnMap {
  const map: ColumnMap = { email: '', consent_source: '', fields: {} }
  const used = new Set<string>()
  // The date goes before the source: `consent date` is the date, bare `consent` is the source.
  for (const field of ['email', 'consent_at', 'consent_source', 'first_name', 'last_name', 'locale', 'tags'] as const) {
    const match = headers.find((h) => !used.has(h) && GUESSES[field].test(squash(h)))
    if (match === undefined) continue
    used.add(match)
    map[field] = match
  }
  return map
}

/** Every header the map names, to tell a mapped column from a free one. */
export function mappedHeaders(map: ColumnMap): string[] {
  return [
    map.email,
    map.consent_source,
    map.consent_at,
    map.first_name,
    map.last_name,
    map.locale,
    map.tags,
    ...Object.keys(map.fields ?? {}),
  ].filter((h): h is string => typeof h === 'string' && h !== '')
}

/** The map as the server takes it: unmapped optional fields are left out, not sent empty. */
export function toColumnMap(map: ColumnMap): ColumnMap {
  const out: ColumnMap = { email: map.email, consent_source: map.consent_source, fields: map.fields ?? {} }
  for (const field of ['consent_at', 'first_name', 'last_name', 'locale', 'tags'] as const) {
    const header = map[field]
    if (typeof header === 'string' && header !== '') out[field] = header
  }
  return out
}
