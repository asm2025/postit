import type { components } from '@/api/schema'

export type TextMeasure = components['schemas']['TextMeasure']
export type TextRules = components['schemas']['TextRules']

/*
 * An exact port of `backend/crates/core/src/validation/text.rs` (`measure`) and `compose.rs`
 * (`post_text`), so the counter in the composer says "too long" exactly where the server does. The
 * counter only informs; the server decides validity. When core changes, change this file and its
 * test vectors with it.
 */

const segmenter = new Intl.Segmenter('en', { granularity: 'grapheme' })
const graphemesOf = (text: string): string[] => Array.from(segmenter.segment(text), (s) => s.segment)

/** `char::is_whitespace` in Rust (Unicode White_Space), which JavaScript's `\s` does not match exactly. */
const WHITESPACE = '\\t\\n\\v\\f\\r \\u0085\\u00a0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000'
const WHITESPACE_CHAR = new RegExp(`^[${WHITESPACE}]$`, 'u')
const isWhitespace = (c: string): boolean => WHITESPACE_CHAR.test(c)

const X_URL_WEIGHT = 23

/** Sentence punctuation that ends a link rather than belonging to it. */
const URL_TRAILING = new Set(['.', ',', ';', ':', '!', '?', ')', ']', '}', "'", '"'])

const hasUrlScheme = (run: string): boolean => /^https?:\/\//i.test(run)

function charWeight(codePoint: number): number {
  const inRange =
    codePoint <= 0x10ff ||
    (codePoint >= 0x2000 && codePoint <= 0x200d) ||
    (codePoint >= 0x2010 && codePoint <= 0x201f) ||
    (codePoint >= 0x2032 && codePoint <= 0x2037)
  return inRange ? 1 : 2
}

function isEmojiSequence(codePoints: number[]): boolean {
  return (
    codePoints.length > 1 &&
    codePoints.some(
      (c) =>
        c === 0x200d ||
        c === 0xfe0f ||
        c === 0x20e3 ||
        (c >= 0x1f1e6 && c <= 0x1f1ff) ||
        (c >= 0x1f3fb && c <= 0x1f3ff),
    )
  )
}

function graphemeWeight(grapheme: string): number {
  const codePoints = Array.from(grapheme, (c) => c.codePointAt(0) ?? 0)
  if (isEmojiSequence(codePoints)) return 2
  return codePoints.reduce((sum, c) => sum + charWeight(c), 0)
}

const weightOf = (text: string): number => graphemesOf(text).reduce((sum, g) => sum + graphemeWeight(g), 0)

/** Splits into alternating runs of whitespace and non-whitespace, as `x_weighted` walks the text. */
function runsOf(text: string): { run: string; whitespace: boolean }[] {
  const out: { run: string; whitespace: boolean }[] = []
  for (const c of text) {
    const whitespace = isWhitespace(c)
    const last = out.at(-1)
    if (last?.whitespace === whitespace) last.run += c
    else out.push({ run: c, whitespace })
  }
  return out
}

function xWeighted(text: string): number {
  let total = 0
  for (const { run, whitespace } of runsOf(text.normalize('NFC'))) {
    if (!whitespace && hasUrlScheme(run)) {
      const chars = Array.from(run)
      let end = chars.length
      while (end > 0 && URL_TRAILING.has(chars[end - 1] ?? '')) end -= 1
      total += X_URL_WEIGHT + weightOf(chars.slice(end).join(''))
    } else {
      total += weightOf(run)
    }
  }
  return total
}

/** The length of `text` the way a platform counts it. */
export function measureText(text: string, measure: TextMeasure): number {
  switch (measure) {
    case 'graphemes':
      return graphemesOf(text).length
    case 'utf16_units':
      return text.length
    case 'bytes':
      return new TextEncoder().encode(text).length
    case 'x_weighted':
      return xWeighted(text)
    case 'code_points':
      return Array.from(text).length
    case 'mastodon_weighted':
      return mastodonWeighted(text)
  }
}

/*
 * Mastodon's weighted count, an exact port of `backend/crates/core/src/validation/mastodon.rs`.
 * A clear link counts 23, a clear mention counts as `@user`, and any other `http://` or
 * `https://` adds 12, so the count may be too high but never too low.
 */

const MASTODON_LINK_WEIGHT = 23
const MASTODON_UNCLEAR_LINK_EXTRA = 12
const MASTODON_MAX_LINK_CHARS = 2000

/** Common top-level domains both Mastodon link grammars see as the end of a host. */
const COMMON_TLDS = new Set([
  'com',
  'org',
  'net',
  'edu',
  'gov',
  'mil',
  'int',
  'info',
  'biz',
  'name',
  'pro',
  'aero',
  'coop',
  'museum',
  'jobs',
  'mobi',
  'travel',
  'cat',
  'tel',
  'asia',
  'post',
  'io',
  'ai',
  'app',
  'dev',
  'tech',
  'online',
  'site',
  'website',
  'blog',
  'shop',
  'store',
  'news',
  'media',
  'social',
  'cloud',
  'host',
  'space',
  'live',
  'world',
  'life',
  'today',
  'email',
  'design',
  'studio',
  'agency',
  'digital',
  'network',
  'solutions',
  'services',
  'systems',
  'software',
  'group',
  'company',
  'center',
  'uk',
  'us',
  'ca',
  'au',
])

/** Labels that, before a two-letter domain, form a public suffix Mastodon 5.0 does not link. */
const PUBLIC_SUFFIX_LABELS = new Set(['co', 'com', 'net', 'org', 'gov', 'edu', 'ac', 'ne', 'or', 'go'])

const REST_CHAR = /^[A-Za-z0-9/_\-.=&?%+~#]$/
const AFTER_MENTION = new Set(['.', ',', '!', '?', ';', ':', ')', '"', "'"])

const isHostLabel = (label: string): boolean =>
  /^[A-Za-z0-9-]+$/.test(label) &&
  !label.startsWith('-') &&
  !label.endsWith('-') &&
  !label.toLowerCase().startsWith('xn--')

const isRestChar = (c: string): boolean => REST_CHAR.test(c)

function charBefore(text: string, at: number): string | undefined {
  if (at <= 0) return undefined
  return Array.from(text.slice(Math.max(0, at - 2), at)).at(-1)
}

function schemeAt(text: string, at: number): { len: number; lowercase: boolean } | undefined {
  const eight = text.slice(at, at + 8)
  if (eight.length >= 8 && /^https:\/\//i.test(eight)) {
    return { len: 8, lowercase: eight.startsWith('https://') }
  }
  const seven = text.slice(at, at + 7)
  if (seven.length >= 7 && /^http:\/\//i.test(seven)) {
    return { len: 7, lowercase: seven.startsWith('http://') }
  }
  return undefined
}

function hostIsClear(host: string): boolean {
  const labels = host.split('.')
  if (labels.length < 2 || labels.length > 5) return false
  if (!labels.every((label) => label !== '' && isHostLabel(label))) return false
  const last = (labels.at(-1) ?? '').toLowerCase()
  if (!COMMON_TLDS.has(last)) return false
  const second = labels[1] ?? ''
  if (
    labels.length === 2 &&
    /^[A-Za-z]{2}$/.test(second) &&
    PUBLIC_SUFFIX_LABELS.has((labels[0] ?? '').toLowerCase())
  ) {
    return false
  }
  return true
}

function restIsClear(rest: string): boolean {
  const chars = Array.from(rest)
  const first = chars.at(0)
  if (first === undefined) return true
  if (first !== '/' && first !== '?') return false
  let previous = first
  for (const c of chars.slice(1)) {
    if (c === '@') {
      if (previous !== '/') return false
    } else if (!isRestChar(c)) return false
    previous = c
  }
  return true
}

/** The trailing punctuation of a clear link token, or `undefined` when the token is not clear. */
function clearLinkTrailing(token: string): string | undefined {
  const schemeLen = token.startsWith('https://') ? 8 : token.startsWith('http://') ? 7 : 0
  if (schemeLen === 0) return undefined
  let end = token.length
  for (;;) {
    const last = Array.from(token.slice(0, end)).at(-1)
    if (last === undefined || !URL_TRAILING.has(last)) break
    end -= last.length
  }
  const trimmed = token.slice(0, end)
  const trailing = token.slice(end)
  if (trimmed.length < schemeLen) return undefined
  const afterScheme = trimmed.slice(schemeLen)
  const slash = afterScheme.indexOf('/')
  const query = afterScheme.indexOf('?')
  const ends = [slash, query].filter((n) => n >= 0)
  const authorityEnd = ends.length > 0 ? Math.min(...ends) : afterScheme.length
  const authority = afterScheme.slice(0, authorityEnd)
  const rest = afterScheme.slice(authorityEnd)
  let host = authority
  const colon = authority.indexOf(':')
  if (colon >= 0) {
    host = authority.slice(0, colon)
    const port = authority.slice(colon + 1)
    if (!/^\d+$/.test(port)) return undefined
    const number = Number(port)
    if (number < 1 || number > 65535) return undefined
  }
  if (!hostIsClear(host) || !restIsClear(rest)) return undefined
  const last = Array.from(trimmed).at(-1) ?? ''
  if (!/^[A-Za-z0-9/]$/.test(last)) return undefined
  return trailing
}

/** The end of the whole mention and of its `@user` part, when a mention is clear at `at`. */
function clearMention(text: string, at: number): { end: number; userEnd: number } | undefined {
  const before = charBefore(text, at)
  if (before !== undefined && !isWhitespace(before) && before !== '(') return undefined
  if (text[at] !== '@') return undefined
  let cursor = at + 1
  const userStart = cursor
  while (cursor < text.length && /^[A-Za-z0-9_]$/.test(text[cursor] ?? '')) cursor += 1
  const userEnd = cursor
  if (userEnd === userStart || text[cursor] !== '@') return undefined
  cursor += 1
  for (;;) {
    const wordStart = cursor
    while (cursor < text.length && /^[A-Za-z0-9]$/.test(text[cursor] ?? '')) cursor += 1
    if (cursor === wordStart) return undefined
    const separator = text[cursor]
    if (
      cursor + 1 < text.length &&
      (separator === '.' || separator === '-') &&
      /^[A-Za-z0-9]$/.test(text[cursor + 1] ?? '')
    ) {
      cursor += 1
      continue
    }
    break
  }
  const end = cursor
  const after = text.slice(end)
  let clear: boolean
  if (after === '') clear = true
  else {
    const first = Array.from(after)[0] ?? ''
    if (isWhitespace(first)) clear = true
    else if (AFTER_MENTION.has(first)) {
      const rest = after.slice(first.length)
      const next = Array.from(rest).at(0)
      clear = next === undefined || isWhitespace(next)
    } else clear = false
  }
  return clear ? { end, userEnd } : undefined
}

interface Piece {
  start: number
  end: number
  weight: number
}

function plainPieces(text: string, from: number, to: number): Piece[] {
  if (to <= from) return []
  const out: Piece[] = []
  for (const segment of segmenter.segment(text.slice(from, to))) {
    const start = from + segment.index
    out.push({ start, end: start + segment.segment.length, weight: 1 })
  }
  return out
}

/** The pieces of `text` as `mastodon_weighted` counts them, each with its own weight. */
function mastodonPieces(text: string): Piece[] {
  const pieces: Piece[] = []
  let plainStart = 0
  let at = 0
  let unclearEnds: number[] = []
  const flush = (to: number) => {
    if (to > plainStart) {
      const segments = Array.from(segmenter.segment(text.slice(plainStart, to)))
      const weights = segments.map(() => 1)
      for (const eventEnd of unclearEnds) {
        const index = segments.findIndex((segment) => {
          const start = plainStart + segment.index
          return start < eventEnd && eventEnd <= start + segment.segment.length
        })
        const target = index >= 0 ? index : segments.length - 1
        if (target >= 0) weights[target] = (weights[target] ?? 1) + MASTODON_UNCLEAR_LINK_EXTRA
      }
      segments.forEach((segment, index) => {
        const start = plainStart + segment.index
        pieces.push({ start, end: start + segment.segment.length, weight: weights[index] ?? 1 })
      })
    }
    plainStart = to
    unclearEnds = []
  }
  while (at < text.length) {
    const scheme = schemeAt(text, at)
    if (scheme) {
      const before = charBefore(text, at)
      const boundary = before === undefined || isWhitespace(before) || before === '(' || before === '"'
      let tokenEnd = at
      while (tokenEnd < text.length) {
        const cp = text.codePointAt(tokenEnd) ?? 0
        const char = String.fromCodePoint(cp)
        if (isWhitespace(char)) break
        tokenEnd += char.length
      }
      const token = text.slice(at, tokenEnd)
      if (boundary && scheme.lowercase && Array.from(token).length <= MASTODON_MAX_LINK_CHARS) {
        const trailing = clearLinkTrailing(token)
        if (trailing !== undefined) {
          flush(at)
          const linkEnd = tokenEnd - trailing.length
          pieces.push({ start: at, end: linkEnd, weight: MASTODON_LINK_WEIGHT })
          pieces.push(...plainPieces(text, linkEnd, tokenEnd))
          at = tokenEnd
          plainStart = tokenEnd
          continue
        }
      }
      unclearEnds.push(at + scheme.len)
      at += scheme.len
      continue
    }
    const mention = clearMention(text, at)
    if (mention) {
      flush(at)
      pieces.push({ start: at, end: mention.end, weight: graphemesOf(text.slice(at, mention.userEnd)).length })
      at = mention.end
      plainStart = at
      continue
    }
    const cp = text.codePointAt(at) ?? 0
    at += String.fromCodePoint(cp).length
  }
  flush(text.length)
  return pieces
}

function mastodonWeighted(text: string): number {
  return mastodonPieces(text).reduce((sum, piece) => sum + piece.weight, 0)
}

/** Punctuation a sentence puts around a link, which is not part of it (Arabic marks included). */
const AROUND_A_LINK = new Set(['.', ',', ';', ':', '!', '?', '(', ')', '[', ']', '<', '>', '"', "'", '،', '؛', '؟'])

function trimAround(word: string): string {
  const chars = Array.from(word)
  let start = 0
  let end = chars.length
  while (start < end && AROUND_A_LINK.has(chars[start] ?? '')) start += 1
  while (end > start && AROUND_A_LINK.has(chars[end - 1] ?? '')) end -= 1
  return chars.slice(start, end).join('')
}

const trimTrailingSlashes = (s: string): string => s.replace(/\/+$/, '')

const splitWhitespace = (text: string): string[] =>
  text.split(new RegExp(`[${WHITESPACE}]+`, 'u')).filter((w) => w !== '')

/** Whether `text` holds `link` as a whole URL, not as the start of a longer one. */
function holdsLink(text: string, link: string): boolean {
  const wanted = trimTrailingSlashes(link)
  return splitWhitespace(text).some((word) => trimTrailingSlashes(trimAround(word)) === wanted)
}

const isAlphanumeric = (c: string): boolean => /^[\p{Alphabetic}\p{N}]$/u.test(c)

/** Whether `lowered` holds `hashtag` as a whole tag, not as the start of a longer one. */
function holdsTag(lowered: string, hashtag: string): boolean {
  let from = 0
  for (;;) {
    const at = lowered.indexOf(hashtag, from)
    if (at < 0) return false
    const next = Array.from(lowered.slice(at + hashtag.length)).at(0)
    if (next === undefined || (!isAlphanumeric(next) && next !== '_')) return true
    from = at + hashtag.length // matches never overlap, as `match_indices` finds them
  }
}

/** A URL as the server stores it (WHATWG form: a bare host gains `/`); an unparseable one stays as typed. */
function hrefOf(link: string): string {
  try {
    return new URL(link).href
  } catch {
    return link
  }
}

/**
 * The text of a post as a platform with no separate link or tag field shows it: the text, then the link
 * unless the text already holds it, then the `#tags` it does not already hold, each part on its own
 * paragraph. With nothing to add the text comes back unchanged.
 */
export function postText(post: { text: string; link?: string | null; tags: readonly string[] }): string {
  const lowered = post.text.toLowerCase()
  const parts: string[] = []
  if (post.text !== '') parts.push(post.text)
  if (post.link) {
    const href = hrefOf(post.link)
    if (!holdsLink(post.text, href)) parts.push(href)
  }
  const tags: string[] = []
  for (const tag of post.tags) {
    const hashtag = `#${tag}`
    const key = hashtag.toLowerCase()
    if (!holdsTag(lowered, key) && !tags.some((t) => t.toLowerCase() === key)) tags.push(hashtag)
  }
  if (tags.length > 0) parts.push(tags.join(' '))
  return parts.join('\n\n')
}

/** The string a platform's limit applies to: the whole post when the platform counts link and tags in it. */
export function countedText(
  base: { text: string; link?: string | null; tags: readonly string[] },
  rules: Pick<TextRules, 'includes_link_and_tags'>,
): string {
  return rules.includes_link_and_tags ? postText(base) : base.text
}

/**
 * Where the overflow of `text` starts, as a UTF-16 index: the end of the longest run of whole graphemes that still
 * fits `max` under `measure`. A text that fits gives its own length. `appended` is the link and tags a platform
 * counts with the text (`includes_link_and_tags`): each candidate cut is measured as the post the platform would
 * count, so the overflow is found where the counter says it is.
 */
export function overflowStart(
  text: string,
  max: number,
  measure: TextMeasure,
  appended?: { link?: string | null; tags: readonly string[] },
): number {
  if (measure === 'mastodon_weighted') {
    const pieces = mastodonPieces(text)
    const counted = (cut: string) => (appended ? postText({ ...appended, text: cut }) : cut)
    if (measureText(counted(text), measure) <= max) return text.length
    const prefixAt = (k: number) => (k === 0 ? '' : text.slice(0, pieces[k - 1]?.end ?? 0))
    let lo = 0
    let hi = pieces.length
    while (lo < hi) {
      const mid = Math.ceil((lo + hi) / 2)
      if (measureText(counted(prefixAt(mid)), measure) <= max) lo = mid
      else hi = mid - 1
    }
    return lo === 0 ? 0 : (pieces[lo - 1]?.end ?? 0)
  }
  const graphemes = graphemesOf(text)
  const prefix = (k: number) => graphemes.slice(0, k).join('')
  const counted = (cut: string) => (appended ? postText({ ...appended, text: cut }) : cut)
  let lo = 0
  let hi = graphemes.length
  while (lo < hi) {
    const mid = Math.ceil((lo + hi) / 2)
    if (measureText(counted(prefix(mid)), measure) <= max) lo = mid
    else hi = mid - 1
  }
  let at = prefix(lo).length
  // A link counts whole (23), so a cut inside one is meaningless: the overflow starts where the link does. Links
  // are found as `x_weighted` finds them: runs between Rust whitespace, without their trailing punctuation.
  if (measure === 'x_weighted') {
    let index = 0
    for (const { run, whitespace } of runsOf(text)) {
      if (!whitespace && hasUrlScheme(run)) {
        const chars = Array.from(run)
        let end = chars.length
        while (end > 0 && URL_TRAILING.has(chars[end - 1] ?? '')) end -= 1
        const link = chars.slice(0, end).join('')
        if (index < at && at < index + link.length) at = index
      }
      index += run.length
    }
  }
  return at
}
