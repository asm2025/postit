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
  }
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
