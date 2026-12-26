import { countedText, measureText, overflowStart, postText, type TextMeasure } from './textMeasure'

describe('overflowStart', () => {
  it('is the UTF-16 index where the text first goes past the limit, in the format own measure', () => {
    const family = '\u{1F469}‍\u{1F469}‍\u{1F467}'
    expect(overflowStart(`abc${family}def`, 4, 'graphemes')).toBe(3 + family.length)
    expect(overflowStart('ééé', 3, 'bytes')).toBe(1)
    expect(overflowStart('ab https://example.com/long', 5, 'x_weighted')).toBe(3)
    expect(overflowStart('你好世界', 5, 'x_weighted')).toBe(2)
    // A link ends before its trailing punctuation, which counts on its own.
    expect(overflowStart('ab https://example.com/x). more text here', 26, 'x_weighted')).toBe(24)
    // A clear link counts whole, so the overflow starts where the link does.
    expect(overflowStart('ab https://example.com/x more', 25, 'mastodon_weighted')).toBe(3)
    expect(overflowStart('ab https://example.com/x', 26, 'mastodon_weighted')).toBe(24)
    // Trailing punctuation after a clear link counts on its own.
    expect(overflowStart('(https://example.com/x).', 25, 'mastodon_weighted')).toBe(23)
    expect(overflowStart('(https://example.com/x).', 24, 'mastodon_weighted')).toBe(22)
  })

  it('is the whole text when it fits', () => {
    expect(overflowStart('short', 280, 'graphemes')).toBe(5)
    expect(overflowStart('', 10, 'bytes')).toBe(0)
  })

  it('counts the link and tags a platform adds to the text', () => {
    // 'hello world', a blank line, and '#tag' is 17 graphemes: with a limit of 12, only 'hello' and its space fit.
    expect(overflowStart('hello world', 12, 'graphemes', { link: null, tags: ['tag'] })).toBe(6)
    expect(overflowStart('hello world', 12, 'graphemes')).toBe(11)
    expect(overflowStart('hello world', 12, 'mastodon_weighted', { link: null, tags: ['tag'] })).toBe(6)
    expect(overflowStart('hello world', 12, 'mastodon_weighted')).toBe(11)
  })
})

const MEASURES: TextMeasure[] = ['graphemes', 'x_weighted', 'utf16_units', 'bytes']

describe('measureText', () => {
  // Every row of core's `measures_table` (validation/text.rs): [graphemes, x_weighted, utf16_units, bytes].
  const table: [string, [number, number, number, number]][] = [
    ['Hello', [5, 5, 5, 5]],
    ['שלום', [4, 4, 4, 8]],
    ['你好', [2, 4, 2, 6]],
    ['👨‍👩‍👧', [1, 2, 8, 18]],
    ['é', [1, 1, 2, 3]],
    ['see https://example.com/a/very/long/path', [40, 27, 40, 40]],
    ['🇺🇸', [1, 2, 4, 8]],
    ['1️⃣', [1, 2, 3, 7]],
  ]
  it.each(table)('counts %j under every measure', (input, expected) => {
    MEASURES.forEach((measure, i) => {
      expect(measureText(input, measure), `${input} as ${measure}`).toBe(expected[i])
    })
  })

  it('counts a family emoji as 1 grapheme, 8 UTF-16 units, 18 bytes', () => {
    const family = '👩‍👩‍👧'
    expect(measureText(family, 'graphemes')).toBe(1)
    expect(measureText(family, 'utf16_units')).toBe(8)
    expect(measureText(family, 'bytes')).toBe(18)
  })

  it('code_points counts Unicode code points', () => {
    expect(measureText('👩‍👩‍👧', 'code_points')).toBe(5)
    expect(measureText('e\u0301', 'code_points')).toBe(2)
    expect(measureText('a', 'code_points')).toBe(1)
  })

  // Every row of core's `mastodon_weighted_vectors` (validation/text.rs).
  const mastodonTable: [string, number][] = [
    ['hello', 5],
    ['👩‍👩‍👧', 1],
    ['https://example.com/a/very/long/path/that/goes/on', 23],
    ['(https://example.com/x).', 26],
    ['see example.com', 15],
    ['https://example.com。あと', 34],
    ['https://foo.invalidtld/x', 36],
    ['HTTPS://EXAMPLE.COM', 31],
    ['https://medium.com/@ann/how-we-grew', 23],
    ['https://mastodon.social/@ann@example.social', 55],
    ['https://a..com/abcdefghijklmnopqrstuvwxyz', 53],
    ['https://-a.com/x', 28],
    ['https://example.com:99999/x', 39],
    ['https://a.b.c.d.e.com/x', 35],
    ['https://co.uk/x', 27],
    ['@ann@example.social hi', 7],
    ['@ann@пример.рф', 14],
    ['mail@ann@example.social', 23],
    ['@ann@example.social.', 5],
    ['hi @ann@example.social.', 8],
    ['@ann@example.social, hi', 8],
    ['@ann@example.social!', 5],
    ['@ann@example.social?', 5],
    ['@ann@example.social;', 5],
    ['@ann@example.social:', 5],
    ['@ann@example.social)', 5],
    ['@ann@example.social"', 5],
    ["@ann@example.social'", 5],
    ['@ann@example.social).', 21],
    ['(https://example.com/x)', 25],
    ['"https://example.com/x"', 25],
    ['"https://example.com/x".', 26],
    ['xhttps://example.com/x', 34],
    ['https://example.com:443/x', 23],
    ['https://example.com:65535/x', 23],
    ['https://example.com:0/x', 35],
    ['https://xn--bcher-kva.com/x', 39],
    ['https://a.home/x', 28],
    ['http://\u0301', 19],
    ['http://\uFE0F', 19],
  ]
  it.each(mastodonTable)('mastodon_weighted counts %j as %i', (input, expected) => {
    expect(measureText(input, 'mastodon_weighted')).toBe(expected)
  })

  it('mastodon_weighted checks a link token up to 2,000 characters', () => {
    const base = 'https://example.com/'
    const atLimit = `${base}${'a'.repeat(1980)}`
    expect(atLimit.length).toBe(2000)
    expect(measureText(atLimit, 'mastodon_weighted')).toBe(23)
    const over = `${base}${'a'.repeat(1981)}`
    expect(measureText(over, 'mastodon_weighted')).toBe(2013)
  })

  it('x_weighted fits 280 ASCII characters in 280', () => {
    expect(measureText('a'.repeat(280), 'x_weighted')).toBe(280)
  })

  it('x_weighted counts Hebrew with niqqud by code point', () => {
    const text = 'שָׁלוֹם'
    expect(measureText(text, 'graphemes')).toBe(4)
    expect(measureText(text, 'x_weighted')).toBe(7)
  })

  it('x_weighted costs a URL 23 wherever it sits', () => {
    expect(measureText('https://a.example/x', 'x_weighted')).toBe(23)
    expect(measureText('a https://a.example/x b', 'x_weighted')).toBe(1 + 1 + 23 + 1 + 1)
    expect(measureText('http://a.example\nnext', 'x_weighted')).toBe(23 + 1 + 4)
  })

  it('x_weighted reads the scheme in any case and counts trailing punctuation as text', () => {
    expect(measureText('HTTPS://a.example/x', 'x_weighted')).toBe(23)
    expect(measureText('https://a.example.', 'x_weighted')).toBe(23 + 1)
    expect(measureText('https://a.example/x?!', 'x_weighted')).toBe(23 + 2)
    expect(measureText('https://a.example/x)', 'x_weighted')).toBe(23 + 1)
  })

  it('x_weighted counts a bare domain as text and a CJK character as 2', () => {
    expect(measureText('example.com', 'x_weighted')).toBe(11)
    expect(measureText('你', 'x_weighted')).toBe(2)
  })

  it('keeps utf16 at or above graphemes and bytes at or above utf16', () => {
    for (const s of ['', 'abc', 'é', '😀😀', 'áb', 'שלום 你好 🇺🇸']) {
      const g = measureText(s, 'graphemes')
      const u = measureText(s, 'utf16_units')
      const b = measureText(s, 'bytes')
      expect(g).toBeLessThanOrEqual(u)
      expect(u).toBeLessThanOrEqual(b)
    }
  })
})

describe('postText', () => {
  const a = 'https://a.example/'
  const post = (text: string, link: string | null, tags: string[]) => ({ text, link, tags })

  // The cases of `composes_text_link_and_tags` in core's compose.rs.
  it('composes the text, the link, and the tags, each on its own paragraph', () => {
    expect(postText(post('hi', null, []))).toBe('hi')
    expect(postText(post('hi', a, []))).toBe('hi\n\nhttps://a.example/')
    expect(postText(post('see https://a.example/ ok', a, []))).toBe('see https://a.example/ ok')
    expect(postText(post('hi', null, ['one', 'two']))).toBe('hi\n\n#one #two')
    expect(postText(post('hi', a, ['one']))).toBe('hi\n\nhttps://a.example/\n\n#one')
    expect(postText(post('I like #Rust', null, ['rust', 'go']))).toBe('I like #Rust\n\n#go')
    expect(postText(post('', a, []))).toBe('https://a.example/')
    expect(postText(post('שלום עולם', null, []))).toBe('שלום עולם')
  })

  // `only_a_whole_link_or_tag_counts_as_already_there`.
  it('counts only a whole link or tag as already there', () => {
    const page = 'https://a.example/page'
    expect(postText(post('Our #rustacean meetup', null, ['rust']))).toBe('Our #rustacean meetup\n\n#rust')
    expect(postText(post('See https://a.example/page2', page, []))).toBe(
      'See https://a.example/page2\n\nhttps://a.example/page',
    )
    expect(postText(post('See (https://a.example/page).', page, []))).toBe('See (https://a.example/page).')
    expect(postText(post('See https://a.example', 'https://a.example/', []))).toBe('See https://a.example')
    expect(postText(post('#rust, always', null, ['rust']))).toBe('#rust, always')
  })

  it('adds a repeated tag once, whatever its case', () => {
    expect(postText(post('hi', null, ['a', 'A']))).toBe('hi\n\n#a')
  })

  it('treats a tag held in other case as held, and one followed by an underscore as longer', () => {
    expect(postText(post('Love #RUST', null, ['rust']))).toBe('Love #RUST')
    expect(postText(post('Love #rust_lang', null, ['rust']))).toBe('Love #rust_lang\n\n#rust')
  })

  it('counts a bare-host link with the slash the server adds', () => {
    expect(postText(post('hi', 'https://a.example', []))).toBe('hi\n\nhttps://a.example/')
  })

  it('trims the Arabic marks the server trims around a link, and no others', () => {
    const link = 'https://a.example/page'
    expect(postText(post('انظر https://a.example/page،', link, []))).toBe('انظر https://a.example/page،')
    expect(postText(post('انظر «https://a.example/page»', link, []))).toBe(
      'انظر «https://a.example/page»' + String.fromCharCode(10, 10) + 'https://a.example/page',
    )
  })
})

describe('countedText', () => {
  const base = { text: 'hi', link: 'https://a.example/', tags: ['one'] }
  it('counts the whole post when the platform counts link and tags in it', () => {
    expect(countedText(base, { includes_link_and_tags: true })).toBe('hi\n\nhttps://a.example/\n\n#one')
  })
  it('counts only the text otherwise', () => {
    expect(countedText(base, { includes_link_and_tags: false })).toBe('hi')
    expect(countedText(base, {})).toBe('hi')
  })
})
