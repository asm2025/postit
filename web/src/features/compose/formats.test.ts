import { platformFixture } from '@/test/fixtures'
import { selectedFormat, type FormatSpec } from './formats'

const rules = (over: Partial<FormatSpec['media']> = {}): FormatSpec['media'] => ({
  aspect_ratios: [],
  kinds: ['image'],
  max_count: 4,
  min_count: 1,
  mime_types: [],
  safe_zones: [],
  ...over,
})
const text = { max: 280, measure: 'graphemes', required: true } as const

const formats: FormatSpec[] = [
  { id: 'text', media: rules({ min_count: 0, max_count: 0, kinds: [] }), text },
  { id: 'image', media: rules(), text },
  { id: 'video', media: rules({ kinds: ['video'], max_count: 1 }), text },
  {
    id: 'reel',
    media: rules({ kinds: ['video'], max_count: 1 }),
    text,
    selected_by: { option: 'kind', value: 'reel' },
  },
]
const descriptor = platformFixture('p1', 'Chirper', { formats })

describe('selectedFormat', () => {
  it('is text without media', () => {
    expect(selectedFormat(descriptor, {}, [])?.id).toBe('text')
  })

  it('infers the first format whose media rules take the files', () => {
    expect(selectedFormat(descriptor, {}, [{ kind: 'image' }, { kind: 'image' }])?.id).toBe('image')
    expect(selectedFormat(descriptor, {}, [{ kind: 'video' }])?.id).toBe('video')
  })

  it('is none when no format takes the files', () => {
    expect(selectedFormat(descriptor, {}, [{ kind: 'video' }, { kind: 'video' }])).toBeNull()
    expect(selectedFormat(descriptor, {}, [{ kind: 'image' }, { kind: 'video' }])).toBeNull()
  })

  it('uses the format an option selects, over inference', () => {
    expect(selectedFormat(descriptor, { kind: 'reel' }, [{ kind: 'video' }])?.id).toBe('reel')
    expect(selectedFormat(descriptor, { kind: 'other' }, [{ kind: 'video' }])?.id).toBe('video')
  })
})
