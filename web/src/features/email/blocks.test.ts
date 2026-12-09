import {
  defaultEmailLanguage,
  draftIndexOfStored,
  emptyDocument,
  hasRawHtmlImage,
  insertMergeTag,
  isComplete,
  moveBlock,
  newBlock,
  storedBlocks,
  type DraftBlock,
} from './blocks'

describe('newBlock', () => {
  it('starts each type empty', () => {
    expect(newBlock('heading')).toEqual({ type: 'heading', level: 'h1', text: '' })
    expect(newBlock('text')).toEqual({ type: 'text', text: '' })
    expect(newBlock('image')).toEqual({ type: 'image', asset: null, alt: '', link: '' })
    expect(newBlock('button')).toEqual({ type: 'button', label: '', url: '' })
    expect(newBlock('divider')).toEqual({ type: 'divider' })
    expect(newBlock('html')).toEqual({ type: 'html', html: '' })
  })
})

describe('isComplete', () => {
  it('an image needs an asset and alt text, and a link that parses when it has one', () => {
    expect(isComplete({ type: 'image', asset: null, alt: 'A cat', link: '' })).toBe(false)
    expect(isComplete({ type: 'image', asset: 'm1', alt: '  ', link: '' })).toBe(false)
    expect(isComplete({ type: 'image', asset: 'm1', alt: 'A cat', link: '' })).toBe(true)
    expect(isComplete({ type: 'image', asset: 'm1', alt: 'A cat', link: 'example.com' })).toBe(false)
    expect(isComplete({ type: 'image', asset: 'm1', alt: 'A cat', link: 'https://example.com/' })).toBe(true)
  })

  it('a button needs a label and an absolute http, https, mailto, or tel link', () => {
    expect(isComplete({ type: 'button', label: '', url: 'https://example.com' })).toBe(false)
    expect(isComplete({ type: 'button', label: 'Buy', url: '' })).toBe(false)
    expect(isComplete({ type: 'button', label: 'Buy', url: 'example.com' })).toBe(false)
    expect(isComplete({ type: 'button', label: 'Buy', url: 'javascript:alert(1)' })).toBe(false)
    expect(isComplete({ type: 'button', label: 'Buy', url: 'ftp://example.com' })).toBe(false)
    for (const url of ['http://example.com', 'https://example.com/x', 'mailto:a@example.com', 'tel:+15550100']) {
      expect(isComplete({ type: 'button', label: 'Buy', url }), url).toBe(true)
    }
  })

  it('the other blocks are always complete', () => {
    expect(isComplete(newBlock('heading'))).toBe(true)
    expect(isComplete(newBlock('text'))).toBe(true)
    expect(isComplete(newBlock('divider'))).toBe(true)
    expect(isComplete(newBlock('html'))).toBe(true)
  })
})

describe('storedBlocks', () => {
  it('keeps the complete blocks in order, in their wire form', () => {
    const drafts: DraftBlock[] = [
      { type: 'heading', level: 'h2', text: 'Hi' },
      { type: 'button', label: 'Buy', url: 'https://ex' },
      { type: 'image', asset: null, alt: '', link: '' },
      { type: 'image', asset: 'm1', alt: 'A cat', link: '' },
      { type: 'button', label: 'Buy', url: ' https://example.com/shop ' },
    ]
    expect(storedBlocks(drafts)).toEqual([
      { type: 'heading', level: 'h2', text: 'Hi' },
      { type: 'button', label: 'Buy', url: 'https://ex' },
      { type: 'image', asset: 'm1', alt: 'A cat' },
      { type: 'button', label: 'Buy', url: 'https://example.com/shop' },
    ])
  })
})

describe('draftIndexOfStored', () => {
  it('finds the draft a stored index points at, skipping unfinished ones', () => {
    const drafts: DraftBlock[] = [newBlock('heading'), newBlock('button'), newBlock('text'), newBlock('divider')]
    expect(draftIndexOfStored(drafts, 0)).toBe(0)
    expect(draftIndexOfStored(drafts, 1)).toBe(2)
    expect(draftIndexOfStored(drafts, 2)).toBe(3)
    expect(draftIndexOfStored(drafts, 3)).toBe(null)
  })
})

describe('moveBlock', () => {
  it('moves one block and leaves the input alone', () => {
    const blocks = ['a', 'b', 'c', 'd']
    expect(moveBlock(blocks, 0, 2)).toEqual(['b', 'c', 'a', 'd'])
    expect(moveBlock(blocks, 3, 2)).toEqual(['a', 'b', 'd', 'c'])
    expect(moveBlock(blocks, 0, -1)).toEqual(blocks)
    expect(blocks).toEqual(['a', 'b', 'c', 'd'])
  })
})

describe('emptyDocument', () => {
  it('a heading and a text block, no subject yet', () => {
    expect(emptyDocument('en-US')).toEqual({
      subject: '',
      preheader: null,
      language: 'en-US',
      blocks: [
        { type: 'heading', level: 'h1', text: '' },
        { type: 'text', text: '' },
      ],
    })
  })
})

describe('defaultEmailLanguage', () => {
  it("is the brand's default language when an email can be written in it, else en-US", () => {
    const brand = (default_language: string | null) => ({
      audience: '',
      avoid_words: [],
      default_language,
      description: '',
      examples: [],
      offerings: '',
    })
    expect(defaultEmailLanguage(brand('en-US'))).toBe('en-US')
    expect(defaultEmailLanguage(brand('de-DE'))).toBe('en-US')
    expect(defaultEmailLanguage(brand(null))).toBe('en-US')
    expect(defaultEmailLanguage(undefined)).toBe('en-US')
  })
})

describe('insertMergeTag', () => {
  it('inserts at the cursor, with or without a fallback', () => {
    expect(insertMergeTag('Hi !', 3, 'first_name', 'there')).toEqual({ text: 'Hi {{first_name|there}}!', cursor: 23 })
    expect(insertMergeTag('Hi ', 3, 'first_name')).toEqual({ text: 'Hi {{first_name}}', cursor: 17 })
    expect(insertMergeTag('Hi ', 3, 'first_name', '  ')).toEqual({ text: 'Hi {{first_name}}', cursor: 17 })
  })

  it('drops braces a fallback cannot hold and clamps the cursor', () => {
    expect(insertMergeTag('x', 99, 'email', 'a{b}c').text).toBe('x{{email|abc}}')
  })
})

describe('hasRawHtmlImage', () => {
  const doc = (html: string) => ({ ...emptyDocument('en-US'), blocks: [{ type: 'html' as const, html }] })

  it('is true for an https image on another host, whatever the scheme case', () => {
    expect(hasRawHtmlImage(doc('<img src="https://cdn.example.com/a.png">'))).toBe(true)
    expect(hasRawHtmlImage(doc('<img src="HTTPS://cdn.example.com/a.png">'))).toBe(true)
  })

  it('is false for http, data, relative, or missing sources', () => {
    expect(hasRawHtmlImage(doc('<img src="http://cdn.example.com/a.png">'))).toBe(false)
    expect(hasRawHtmlImage(doc('<img src="data:image/png;base64,AAAA">'))).toBe(false)
    expect(hasRawHtmlImage(doc('<img src="/a.png"><img>'))).toBe(false)
  })

  it('is false for the app and media origins, true for any other', () => {
    const own = ['https://app.example.com', 'https://media.example.com/']
    expect(hasRawHtmlImage(doc('<img src="https://app.example.com/a.png">'), own)).toBe(false)
    expect(hasRawHtmlImage(doc('<img src="https://media.example.com/m/a.png">'), own)).toBe(false)
    expect(hasRawHtmlImage(doc('<img src="https://media.example.com.evil.test/a.png">'), own)).toBe(true)
  })

  it('reads a relative API base as the page origin, and skips one that does not parse', () => {
    const own = ['/api', 'http://[bad']
    expect(() => hasRawHtmlImage(doc('<img src="https://cdn.example.com/a.png">'), own)).not.toThrow()
    expect(hasRawHtmlImage(doc('<img src="https://cdn.example.com/a.png">'), own)).toBe(true)
    const page = new URL(window.location.href).origin.replace(/^http:/, 'https:')
    expect(hasRawHtmlImage(doc(`<img src="${page}/a.png">`), [`${page}/`, '/api'])).toBe(false)
  })

  it('ignores blocks that are not raw HTML', () => {
    expect(
      hasRawHtmlImage({ ...emptyDocument('en-US'), blocks: [{ type: 'text', text: '<img src="https://x.test/a">' }] }),
    ).toBe(false)
  })
})
