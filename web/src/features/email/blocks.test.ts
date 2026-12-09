import {
  defaultEmailLanguage,
  draftIndexOfStored,
  emptyDocument,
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
