import type { components } from '@/api/schema'

export type EmailBlock = components['schemas']['EmailBlock']
export type EmailDocument = components['schemas']['EmailDocument']
export type EmailLanguage = components['schemas']['EmailLanguage']
type BrandProfileDto = components['schemas']['BrandProfileDto']

/** An image block before an image is picked: the wire type requires `asset`, so it cannot be stored yet. */
export interface ImageDraft {
  type: 'image'
  asset: null
  alt: string
  link: string
}

/** A button block whose label or link may not be written yet: `url` is any text until it parses. */
export interface ButtonDraft {
  type: 'button'
  label: string
  url: string
}

/** One block as the editor holds it: a stored block, or an image or button that is not finished. */
export type DraftBlock = EmailBlock | ImageDraft | ButtonDraft

/** Every language an email can be written in, and the direction its body runs in. */
export const EMAIL_LANGUAGE_DIR: Record<EmailLanguage, 'ltr' | 'rtl'> = { 'en-US': 'ltr' }
export const EMAIL_LANGUAGES = Object.keys(EMAIL_LANGUAGE_DIR) as EmailLanguage[]

/** The id the email preview of an account carries, for links that point at it. */
export const emailPreviewId = (account: string) => `email-preview-${account}`

/** The largest raw HTML block the email agent accepts, in bytes of its source (100 KiB). */
export const HTML_BLOCK_MAX_BYTES = 102_400

const LINK_SCHEMES = new Set(['http:', 'https:', 'mailto:', 'tel:'])

/** Whether `url` is an absolute link the email agent sends: `http`, `https`, `mailto`, or `tel`. */
export function isSendableLink(url: string): boolean {
  try {
    return LINK_SCHEMES.has(new URL(url.trim()).protocol)
  } catch {
    return false
  }
}

export function newBlock(type: EmailBlock['type']): DraftBlock {
  switch (type) {
    case 'heading':
      return { type, level: 'h1', text: '' }
    case 'text':
      return { type, text: '' }
    case 'image':
      return { type, asset: null, alt: '', link: '' }
    case 'button':
      return { type, label: '', url: '' }
    case 'divider':
      return { type }
    case 'html':
      return { type, html: '' }
  }
}

/** The optional link of an image, as text: empty when it has none. */
export const imageLink = (block: { link?: string | null }) => block.link ?? ''

/**
 * Whether the block can be stored: an image with an asset and alt text (and a link that parses, when it has one), a
 * button with a label and a sendable link; every other block always.
 */
export function isComplete(block: DraftBlock): block is EmailBlock {
  switch (block.type) {
    case 'image': {
      const link = imageLink(block).trim()
      return block.asset !== null && block.alt.trim() !== '' && (link === '' || isSendableLink(link))
    }
    case 'button':
      return block.label.trim() !== '' && isSendableLink(block.url)
    default:
      return true
  }
}

/** The block as the wire carries it: an image without a link has none, a link has no surrounding spaces. */
function wireForm(block: EmailBlock): EmailBlock {
  if (block.type === 'image') {
    const link = imageLink(block).trim()
    const out: EmailBlock = { type: 'image', asset: block.asset, alt: block.alt }
    return link === '' ? out : { ...out, link }
  }
  if (block.type === 'button') return { ...block, url: block.url.trim() }
  return block
}

/** The blocks that can be stored, in order: the document's body. */
export function storedBlocks(drafts: readonly DraftBlock[]): EmailBlock[] {
  return drafts.filter(isComplete).map(wireForm)
}

/** The draft a stored block's index points at (a violation's `email.blocks[i]`), or null past the last one. */
export function draftIndexOfStored(drafts: readonly DraftBlock[], stored: number): number | null {
  let seen = -1
  for (const [i, block] of drafts.entries()) {
    if (isComplete(block)) seen += 1
    if (seen === stored) return i
  }
  return null
}

/** `blocks` with the one at `from` moved to `to`; out of range leaves them as they are. */
export function moveBlock<T>(blocks: readonly T[], from: number, to: number): T[] {
  const out = [...blocks]
  if (from < 0 || from >= out.length || to < 0 || to >= out.length) return out
  const [moved] = out.splice(from, 1)
  out.splice(to, 0, moved)
  return out
}

/** What a new email shows before anything is written: no subject, a heading and a paragraph. */
export function emptyDocument(language: EmailLanguage): EmailDocument {
  return { subject: '', preheader: null, language, blocks: [newBlock('heading'), newBlock('text')] as EmailBlock[] }
}

const isEmailLanguage = (tag: string | null | undefined): tag is EmailLanguage =>
  tag != null && (EMAIL_LANGUAGES as string[]).includes(tag)

/** The brand profile's default language when an email can be written in it, else `en-US`. */
export function defaultEmailLanguage(brand: BrandProfileDto | undefined): EmailLanguage {
  const tag = brand?.default_language
  return isEmailLanguage(tag) ? tag : 'en-US'
}

/**
 * `text` with a merge tag inserted at `cursor`: `{{field|fallback}}`, or `{{field}}` without a fallback. Braces
 * cannot be in a fallback (the tag would not parse), so they are dropped. Answers the cursor after the tag.
 */
export function insertMergeTag(
  text: string,
  cursor: number,
  field: string,
  fallback?: string,
): { text: string; cursor: number } {
  const at = Math.max(0, Math.min(cursor, text.length))
  const clean = (fallback ?? '').replace(/[{}]/g, '').trim()
  const tag = clean === '' ? `{{${field}}}` : `{{${field}|${clean}}}`
  return { text: text.slice(0, at) + tag + text.slice(at), cursor: at + tag.length }
}

/** Blocks compared by value, a missing key and `null` alike, so the server's answer matches what was written. */
export function sameBlocks(a: readonly DraftBlock[], b: readonly DraftBlock[]): boolean {
  const stable = (blocks: readonly DraftBlock[]) =>
    JSON.stringify(blocks, (_key, v: unknown) =>
      v && typeof v === 'object' && !Array.isArray(v)
        ? Object.fromEntries(
            Object.entries(v as Record<string, unknown>)
              .filter(([, x]) => x !== null && x !== undefined)
              .sort(([x], [y]) => x.localeCompare(y)),
          )
        : v,
    )
  return stable(a) === stable(b)
}

/**
 * Whether a raw HTML block loads an image from another site: an `https` image, since the sanitizer drops every other
 * scheme, whose host is none of `own` (origins the app and its media are served from, which the preview's policy
 * allows). The block's text is parsed into an inert document that is never inserted into the app's, so nothing in it
 * runs or loads.
 */
export function hasRawHtmlImage(doc: EmailDocument, own: readonly string[] = []): boolean {
  const parser = new DOMParser()
  // A relative base (an API served from the app's own origin) is read against the page; one that does not parse is
  // no origin at all.
  const ownOrigins = new Set(
    own.flatMap((o) => {
      try {
        return [new URL(o, window.location.href).origin]
      } catch {
        return []
      }
    }),
  )
  return doc.blocks.some(
    (block) =>
      block.type === 'html' &&
      [...parser.parseFromString(block.html, 'text/html').querySelectorAll('img[src^="https:" i]')].some((img) => {
        try {
          return !ownOrigins.has(new URL(img.getAttribute('src') ?? '').origin)
        } catch {
          return false
        }
      }),
  )
}
