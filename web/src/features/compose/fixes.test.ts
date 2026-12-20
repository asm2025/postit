import type { Violation } from '@/components/kit/ViolationList'
import { applyFix } from './fixes'
import { emptyState, reduce, type ComposerState } from './state'

const withMedia = (): ComposerState =>
  reduce(
    reduce(emptyState(), {
      type: 'setBase',
      patch: {
        text: 'shared',
        media: [
          { media_id: 'm1', alt_text: null },
          { media_id: 'm2', alt_text: null },
          { media_id: 'm3', alt_text: null },
        ],
      },
    }),
    { type: 'setTargets', targets: ['a1'] },
  )

const fixOf = (fix: Violation['fix']): Violation => ({ code: 'media_count', fix })

describe('applyFix', () => {
  it('remove_media drops the file from the shared post', () => {
    const action = applyFix(withMedia(), null, fixOf({ type: 'remove_media', index: 1 }))
    expect(action).toEqual({
      type: 'setBase',
      patch: { media: [expect.objectContaining({ media_id: 'm1' }), expect.objectContaining({ media_id: 'm3' })] },
    })
  })

  it('remove_media without an index drops every file', () => {
    expect(applyFix(withMedia(), null, fixOf({ type: 'remove_media' }))).toEqual({
      type: 'setBase',
      patch: { media: [] },
    })
  })

  it('too many files keep the first ones the format takes, not none', () => {
    const tooMany: Violation = { ...fixOf({ type: 'remove_media' }), params: { min: 0, max: 2, actual: 3 } as never }
    expect(applyFix(withMedia(), null, tooMany)).toEqual({
      type: 'setBase',
      patch: { media: [expect.objectContaining({ media_id: 'm1' }), expect.objectContaining({ media_id: 'm2' })] },
    })
    expect(applyFix(withMedia(), 'a1', tooMany)).toMatchObject({ override: { patch: { media: ['m1', 'm2'] } } })
  })

  it('remove_media on a target changes only that target, starting from the post files', () => {
    const action = applyFix(withMedia(), 'a1', fixOf({ type: 'remove_media', index: 0 }))
    expect(action).toEqual({
      type: 'setOverride',
      account: 'a1',
      override: { patch: { media: ['m2', 'm3'] }, options: {} },
    })
  })

  it('remove_media on a target that already picked files works on its own list', () => {
    const state = reduce(withMedia(), {
      type: 'setOverride',
      account: 'a1',
      override: { patch: { media: ['m3', 'm1'], text: 'own' }, options: { board: 'b' } },
    })
    expect(applyFix(state, 'a1', fixOf({ type: 'remove_media', index: 0 }))).toEqual({
      type: 'setOverride',
      account: 'a1',
      override: { patch: { media: ['m1'], text: 'own' }, options: { board: 'b' } },
    })
  })

  it('shorten_text on the shared post only asks to focus the text', () => {
    expect(applyFix(withMedia(), null, fixOf({ type: 'shorten_text', max: 100 }))).toEqual({
      focus: 'text',
      account: null,
      max: 100,
    })
  })

  it('shorten_text on a target opens its own text with the shared text copied in', () => {
    expect(applyFix(withMedia(), 'a1', fixOf({ type: 'shorten_text', max: 100 }))).toEqual({
      focus: 'text',
      account: 'a1',
      max: 100,
      open: {
        type: 'setOverride',
        account: 'a1',
        override: { patch: { text: 'shared' }, options: {} },
      },
    })
  })

  it('shorten_text on a target that has its own text does not overwrite it', () => {
    const state = reduce(withMedia(), {
      type: 'setOverride',
      account: 'a1',
      override: { patch: { text: 'already own' }, options: {} },
    })
    expect(applyFix(state, 'a1', fixOf({ type: 'shorten_text', max: 5 }))).toEqual({
      focus: 'text',
      account: 'a1',
      max: 5,
    })
  })

  it('fit and trim are hints, and no fix is nothing', () => {
    expect(applyFix(withMedia(), null, fixOf({ type: 'fit', aspect: '1:1' }))).toBeNull()
    expect(applyFix(withMedia(), null, fixOf({ type: 'trim', max_ms: 1000 }))).toBeNull()
    expect(applyFix(withMedia(), null, { code: 'text_required' })).toBeNull()
  })
})
