import { postFixture } from '@/test/fixtures'
import {
  basePatch,
  changedOverrides,
  emptyState,
  isDirty,
  reduce,
  snapshotOf,
  type AiDraftDto,
  type ComposerAction,
  type ComposerState,
} from './state'

const run = (state: ComposerState, ...actions: ComposerAction[]) => actions.reduce(reduce, state)

const loaded = (over = {}) => reduce(emptyState(), { type: 'load', post: postFixture(over), etag: '"v1-abc"' })

const serverOverride = (account: string, patch: object, options: Record<string, never> = {}) => ({
  account_id: account,
  patch,
  options,
  updated_at: 'x',
})

describe('composer state', () => {
  it('drops removed files from every target subset, and the subset once the post has no files', () => {
    const state = run(
      emptyState(),
      {
        type: 'setBase',
        patch: {
          media: [
            { media_id: 'm1', alt_text: null },
            { media_id: 'm2', alt_text: null },
          ],
        },
      },
      { type: 'setTargets', targets: ['a1', 'a2'] },
      { type: 'setOverride', account: 'a1', override: { patch: { media: ['m1'], text: 'own' }, options: {} } },
      { type: 'setOverride', account: 'a2', override: { patch: { media: ['m2'] }, options: {} } },
    )

    const fewer = reduce(state, { type: 'setBase', patch: { media: [{ media_id: 'm2', alt_text: null }] } })
    expect(fewer.overrides.a1.patch).toEqual({ media: [], text: 'own' })
    expect(fewer.overrides.a2).toBe(state.overrides.a2)

    const none = reduce(fewer, { type: 'setBase', patch: { media: [] } })
    expect(none.overrides.a1.patch).toEqual({ text: 'own' })
    expect(none.overrides.a2.patch).toEqual({})
  })

  it('loads a post with its etag and keeps it as the saved version', () => {
    const state = loaded({
      text: 'Hi',
      tags: ['a'],
      targets: ['a1'],
      media: [
        { media_id: 'm2', position: 1, alt_text: null },
        { media_id: 'm1', position: 0, alt_text: 'cat' },
      ],
    })

    expect(state.etag).toBe('"v1-abc"')
    expect(state.base.media).toEqual([
      { media_id: 'm1', alt_text: 'cat' },
      { media_id: 'm2', alt_text: null },
    ])
    expect(isDirty(state)).toBe(false)
    expect(state.generationId).toBeNull()
  })

  it('isDirty after an edit and clean after saved', () => {
    const state = loaded()
    const edited = reduce(state, { type: 'setBase', patch: { text: 'Hello!' } })
    expect(isDirty(edited)).toBe(true)

    const saved = reduce(edited, { type: 'saved', post: postFixture({ text: 'Hello!', version: 2 }), etag: '"v2-def"' })
    expect(isDirty(saved)).toBe(false)
    expect(saved.etag).toBe('"v2-def"')
    expect(saved.version).toBe(2)
  })

  it('a new empty composer is not dirty, a typed one is', () => {
    expect(isDirty(emptyState())).toBe(false)
    expect(isDirty(reduce(emptyState(), { type: 'setBase', patch: { text: 'x' } }))).toBe(true)
  })

  it('does not care in which order targets are picked', () => {
    const state = loaded({ targets: ['a1', 'a2'] })
    expect(isDirty(reduce(state, { type: 'setTargets', targets: ['a2', 'a1'] }))).toBe(false)
  })

  it('setTargets drops overrides of removed targets', () => {
    const state = run(
      loaded({ targets: ['a1', 'a2'] }),
      { type: 'setOverride', account: 'a1', override: { patch: { text: 'one' }, options: {} } },
      { type: 'setOverride', account: 'a2', override: { patch: { text: 'two' }, options: {} } },
      { type: 'setTargets', targets: ['a2'] },
    )

    expect(Object.keys(state.overrides)).toEqual(['a2'])
  })

  it('changedOverrides lists puts and removes', () => {
    const base = loaded({
      targets: ['a1', 'a2', 'a3'],
      overrides: [serverOverride('a1', { text: 'keep' }), serverOverride('a2', { text: 'old' })],
    })
    const state = run(
      base,
      { type: 'setOverride', account: 'a2', override: { patch: { text: 'new' }, options: {} } },
      { type: 'setOverride', account: 'a3', override: { patch: {}, options: { board: 'b' } } },
      { type: 'setOverride', account: 'a1', override: null },
    )

    expect(changedOverrides(state)).toEqual({ put: ['a2', 'a3'], remove: ['a1'] })
  })

  it('override patches never carry options', () => {
    const state = run(loaded({ targets: ['a1'] }), {
      type: 'setOverride',
      account: 'a1',
      override: { patch: { text: 't', options: { sneaky: 1 } as never }, options: { board: 'b' } },
    })
    expect(state.overrides.a1).toEqual({ patch: { text: 't' }, options: { board: 'b' } })

    const fromServer = loaded({
      targets: ['a1'],
      overrides: [serverOverride('a1', { text: 't', options: { stale: 1 } }, { board: 'b' } as never)],
    })
    expect(fromServer.overrides.a1).toEqual({ patch: { text: 't' }, options: { board: 'b' } })
  })

  const draft = (over: Partial<AiDraftDto> = {}): AiDraftDto => ({
    post: { kind: 'post', text: 'AI text', tags: ['ai'], link: null, media: [] },
    overrides: {},
    ...over,
  })

  it('applyDraft fills base and overrides and marks disclosure and the generation', () => {
    const state = run(
      loaded({ text: 'old', targets: ['a1', 'a2'] }),
      { type: 'setOverride', account: 'a2', override: { patch: {}, options: { board: 'b' } } },
      {
        type: 'applyDraft',
        draft: draft({ overrides: { a2: { text: 'for a2', options: { ignored: true } as never } } }),
        generationId: 'g1',
        sent: ['a1', 'a2'],
      },
    )

    expect(state.base).toMatchObject({ text: 'AI text', tags: ['ai'], disclose_ai_generated: true })
    expect(state.overrides.a2).toEqual({ patch: { text: 'for a2' }, options: { board: 'b' } })
    expect(state.generationId).toBe('g1')
    expect(isDirty(state)).toBe(true)
  })

  it('applyDraft pins unsent targets to the old shared text', () => {
    const state = run(
      loaded({ text: 'old', tags: ['t'], link: 'https://x.example/', targets: ['a1', 'a2', 'a3'] }),
      { type: 'setOverride', account: 'a3', override: { patch: { text: 'mine' }, options: {} } },
      { type: 'applyDraft', draft: draft(), generationId: 'g1', sent: ['a1'] },
    )

    expect(state.overrides.a2).toEqual({
      patch: { text: 'old', tags: ['t'], link: 'https://x.example/' },
      options: {},
    })
    expect(state.overrides.a3.patch).toEqual({ text: 'mine' }) // already its own
    expect(state.overrides.a1).toBeUndefined() // sent: takes the new shared text
    expect(state.base.text).toBe('AI text')
  })

  it('applyDraft skips a target removed while the draft was written, so the draft can be saved clean', () => {
    const state = run(
      loaded({ text: 'old', targets: ['a1', 'a2'] }),
      { type: 'setTargets', targets: ['a1'] },
      {
        type: 'applyDraft',
        draft: draft({ overrides: { a1: { text: 'for a1' }, a2: { text: 'for a2' } } }),
        generationId: 'g1',
        sent: ['a1', 'a2'],
      },
    )
    expect(state.overrides.a2).toBeUndefined()
    expect(state.overrides.a1.patch).toEqual({ text: 'for a1' })
    expect(changedOverrides(state)).toEqual({ put: ['a1'], remove: [] })
  })

  it('applyDraft drops an override that says what the shared post says, so the account uses the shared post', () => {
    const state = run(loaded({ text: 'old', targets: ['a1', 'a2'] }), {
      type: 'applyDraft',
      draft: draft({ overrides: { a1: { text: 'AI text', tags: ['ai'], link: null }, a2: { text: 'for a2' } } }),
      generationId: 'g1',
      sent: ['a1', 'a2'],
    })

    expect(state.overrides.a1).toBeUndefined()
    expect(state.overrides.a2.patch).toEqual({ text: 'for a2' })
    expect(changedOverrides(state)).toEqual({ put: ['a2'], remove: [] })
  })

  it('applyDraft keeps only the override fields that differ from the shared post', () => {
    const state = run(loaded({ text: 'old', targets: ['a1'] }), {
      type: 'applyDraft',
      draft: draft({ overrides: { a1: { text: 'AI text', tags: ['other'] } } }),
      generationId: 'g1',
      sent: ['a1'],
    })

    expect(state.overrides.a1.patch).toEqual({ tags: ['other'] })
  })

  it('applyDraft keeps an account that has its own options even when its text matches the shared post', () => {
    const state = run(
      loaded({ text: 'old', targets: ['a1'] }),
      { type: 'setOverride', account: 'a1', override: { patch: {}, options: { board: 'b' } } },
      {
        type: 'applyDraft',
        draft: draft({ overrides: { a1: { text: 'AI text' } } }),
        generationId: 'g1',
        sent: ['a1'],
      },
    )

    expect(state.overrides.a1).toEqual({ patch: {}, options: { board: 'b' } })
  })

  it('saved records the generation', () => {
    const state = run(
      loaded(),
      { type: 'applyDraft', draft: draft(), generationId: 'g1', sent: [] },
      { type: 'saved', post: postFixture({ text: 'AI text', tags: ['ai'], version: 2 }), etag: '"v2-x"' },
    )

    expect(state.generationId).toBe('g1')
    expect(state.saved?.generationId).toBe('g1')
    expect(isDirty(state)).toBe(false)
  })

  describe('undo', () => {
    const generated = () =>
      run(
        loaded({ text: 'typed', tags: ['t'], targets: ['a1', 'a2'] }),
        { type: 'setOverride', account: 'a2', override: { patch: { text: 'mine' }, options: { board: 'b' } } },
        {
          type: 'applyDraft',
          draft: draft({ overrides: { a1: { text: 'for a1' }, a2: { text: 'for a2' } } }),
          generationId: 'g1',
          sent: ['a1', 'a2'],
        },
      )

    it('undo restores the text before the draft', () => {
      const before = loaded({ text: 'typed', tags: ['t'], targets: ['a1', 'a2'] })
      const withOverride = reduce(before, {
        type: 'setOverride',
        account: 'a2',
        override: { patch: { text: 'mine' }, options: { board: 'b' } },
      })
      const state = generated()
      expect(state.base.text).toBe('AI text')
      expect(state.beforeDraft).not.toBeNull()

      const undone = reduce(state, { type: 'undoDraft' })
      expect(undone.base).toEqual(withOverride.base)
      expect(undone.overrides).toEqual(withOverride.overrides)
      expect(undone.generationId).toBeNull()
      expect(undone.beforeDraft).toBeNull()
      expect(isDirty(undone)).toBe(true) // the override it holds is not saved
    })

    it('undo does nothing without a draft to undo', () => {
      const state = loaded({ text: 'typed' })
      expect(reduce(state, { type: 'undoDraft' })).toBe(state)
    })

    it('undo brings back an earlier generation, not a missing one', () => {
      const first = reduce(loaded(), { type: 'applyDraft', draft: draft(), generationId: 'g1', sent: [] })
      const second = reduce(first, {
        type: 'applyDraft',
        draft: draft({ post: { kind: 'post', text: 'AI text 2', tags: [], link: null, media: [] } }),
        generationId: 'g2',
        sent: [],
      })
      expect(reduce(second, { type: 'undoDraft' }).generationId).toBe('g1')
    })

    it('an edit after generating clears undo', () => {
      for (const action of [
        { type: 'setBase', patch: { text: 'more' } },
        { type: 'setTargets', targets: ['a1'] },
        { type: 'setOverride', account: 'a1', override: null },
      ] as ComposerAction[]) {
        expect(reduce(generated(), action).beforeDraft, action.type).toBeNull()
      }
    })

    it('load clears undo, so undo never writes an older state over the server', () => {
      const state = reduce(generated(), {
        type: 'load',
        post: postFixture({ text: 'theirs', version: 5 }),
        etag: '"v5"',
      })
      expect(state.beforeDraft).toBeNull()
      expect(reduce(state, { type: 'undoDraft' })).toBe(state)
    })

    it('undo survives a save', () => {
      const saved = reduce(generated(), {
        type: 'saved',
        post: postFixture({ text: 'AI text', tags: ['ai'], version: 2, targets: ['a1', 'a2'] }),
        etag: '"v2-x"',
      })
      expect(saved.beforeDraft).not.toBeNull()
      const undone = reduce(saved, { type: 'undoDraft' })
      expect(undone.base.text).toBe('typed')
      expect(isDirty(undone)).toBe(true) // making the composer dirty again, as any edit would
    })

    it('undo survives a partial save step', () => {
      const step = reduce(generated(), {
        type: 'savedStep',
        post: postFixture({ text: 'AI text', version: 2, targets: ['a1', 'a2'] }),
        etag: '"v2-x"',
        part: 'base',
        generationId: 'g1',
      })
      expect(step.beforeDraft).not.toBeNull()
    })
  })

  describe('generation_id on a patch', () => {
    const draftFor = () =>
      reduce(loaded({ text: 'old', targets: ['a1'] }), {
        type: 'applyDraft',
        draft: draft(),
        generationId: 'g1',
        sent: ['a1'],
      })

    it('is sent the first time after generating', () => {
      expect(basePatch(draftFor())).toMatchObject({ text: 'AI text', generation_id: 'g1' })
    })

    it('is sent even when nothing else in the shared post changed', () => {
      const state = reduce(loaded({ text: 'AI text', tags: ['ai'], targets: ['a1'], disclose_ai_generated: true }), {
        type: 'applyDraft',
        draft: draft(),
        generationId: 'g1',
        sent: ['a1'],
      })
      expect(basePatch(state)).toEqual({ generation_id: 'g1' })
    })

    it('is not sent again once saved', () => {
      const saved = reduce(draftFor(), {
        type: 'savedStep',
        post: postFixture({
          text: 'AI text',
          tags: ['ai'],
          disclose_ai_generated: true,
          version: 2,
          targets: ['a1'],
        }),
        etag: '"v2-x"',
        part: 'base',
        generationId: 'g1',
      })
      const edited = reduce(saved, { type: 'setBase', patch: { text: 'AI text, edited' } })
      expect(basePatch(edited)).toEqual({ text: 'AI text, edited' })
    })

    it('is still sent for a draft that arrived while the save that sent an older one ran', () => {
      const newer = reduce(draftFor(), {
        type: 'applyDraft',
        draft: draft({ post: { kind: 'post', text: 'AI text 2', tags: [], link: null, media: [] } }),
        generationId: 'g2',
        sent: ['a1'],
      })
      const answered = reduce(newer, {
        type: 'savedStep',
        post: postFixture({ text: 'AI text', tags: ['ai'], disclose_ai_generated: true, version: 2, targets: ['a1'] }),
        etag: '"v2-x"',
        part: 'base',
        generationId: 'g1',
      })
      expect(answered.saved?.generationId).toBe('g1')
      expect(basePatch(answered)).toMatchObject({ text: 'AI text 2', generation_id: 'g2' })
    })

    it('survives a conflict: reapplying the unsaved draft sends it again', () => {
      const snapshot = snapshotOf(draftFor())
      expect(snapshot.generationId).toBe('g1')
      const reloaded = reduce(draftFor(), {
        type: 'load',
        post: postFixture({ text: 'theirs', version: 3, targets: ['a1'] }),
        etag: '"v3"',
      })
      const back = reduce(reloaded, { type: 'reapply', snapshot })
      expect(back.generationId).toBe('g1')
      expect(basePatch(back)).toMatchObject({ text: 'AI text', generation_id: 'g1' })
    })

    it('a conflict does not carry a generation the server already linked', () => {
      const linked = reduce(draftFor(), {
        type: 'savedStep',
        post: postFixture({ text: 'AI text', tags: ['ai'], disclose_ai_generated: true, version: 2, targets: ['a1'] }),
        etag: '"v2-x"',
        part: 'base',
        generationId: 'g1',
      })
      expect(snapshotOf(linked).generationId).toBeNull()
    })

    it('is not sent for a draft that never came from AI', () => {
      const state = reduce(loaded({ targets: ['a1'] }), { type: 'setBase', patch: { text: 'typed' } })
      expect(basePatch(state)).toEqual({ text: 'typed' })
    })
  })

  it('savedStep keeps finished parts out of the next save', () => {
    const state = run(
      loaded({ targets: ['a1'] }),
      { type: 'setBase', patch: { text: 'changed' } },
      { type: 'setOverride', account: 'a1', override: { patch: { text: 'own' }, options: {} } },
    )
    expect(basePatch(state)).toEqual({ text: 'changed' })
    expect(changedOverrides(state).put).toEqual(['a1'])

    const afterBase = reduce(state, {
      type: 'savedStep',
      post: postFixture({ text: 'changed', version: 2, targets: ['a1'] }),
      etag: '"v2-a"',
      part: 'base',
      generationId: null,
    })
    expect(basePatch(afterBase)).toEqual({})
    expect(changedOverrides(afterBase).put).toEqual(['a1'])
    expect(afterBase.etag).toBe('"v2-a"')

    const afterOverride = reduce(afterBase, {
      type: 'savedStep',
      post: postFixture({
        text: 'changed',
        version: 3,
        targets: ['a1'],
        overrides: [serverOverride('a1', { text: 'own' })],
      }),
      etag: '"v3-b"',
      part: { account: 'a1' },
      generationId: null,
    })
    expect(changedOverrides(afterOverride)).toEqual({ put: [], remove: [] })
    expect(isDirty(afterOverride)).toBe(false)
    expect(afterOverride.etag).toBe('"v3-b"')
  })

  it('an email saved without its empty preview text is clean', () => {
    const email = { subject: 'Hi', language: 'en-US', blocks: [{ type: 'text', text: 'Hello' }] }
    const state = run(loaded({ targets: ['a1'] }), {
      type: 'setOverride',
      account: 'a1',
      override: { patch: { email: { ...email, preheader: null } }, options: {} },
    } as Parameters<typeof reduce>[1])
    const saved = reduce(state, {
      type: 'savedStep',
      // The server leaves the empty `preheader` out of its answer.
      post: postFixture({ version: 2, targets: ['a1'], overrides: [serverOverride('a1', { email })] }),
      etag: '"v2-a"',
      part: { account: 'a1' },
      generationId: null,
    })
    expect(isDirty(saved)).toBe(false)
  })

  it('taking the shared link off an account that already has an override is a change to save', () => {
    const shared = { targets: ['a1'], link: 'https://x.example/' }
    const before = loaded({ ...shared, overrides: [serverOverride('a1', { text: 'own' })] })
    const removed = run(before, {
      type: 'setOverride',
      account: 'a1',
      override: { patch: { text: 'own', link: null }, options: {} },
    })
    expect(isDirty(removed)).toBe(true)
    expect(changedOverrides(removed)).toEqual({ put: ['a1'], remove: [] })

    // Saved, it is clean, and giving the shared link back is a change again.
    const saved = loaded({ ...shared, overrides: [serverOverride('a1', { text: 'own', link: null })] })
    expect(isDirty(saved)).toBe(false)
    const back = run(saved, {
      type: 'setOverride',
      account: 'a1',
      override: { patch: { text: 'own' }, options: {} },
    })
    expect(changedOverrides(back)).toEqual({ put: ['a1'], remove: [] })
  })

  it('a first save that stops halfway continues with only what is left', () => {
    const typed = run(
      emptyState(),
      { type: 'setBase', patch: { text: 'new' } },
      { type: 'setTargets', targets: ['a1'] },
      { type: 'setOverride', account: 'a1', override: { patch: { text: 'own' }, options: {} } },
    )
    const created = reduce(typed, {
      type: 'savedStep',
      post: postFixture({ id: 'p9', text: 'new', targets: ['a1'] }),
      etag: '"v1-a"',
      part: 'base',
      generationId: null,
    })

    expect(created.postId).toBe('p9')
    expect(basePatch(created)).toEqual({})
    expect(changedOverrides(created).put).toEqual(['a1'])
  })

  it('reapply puts the snapshot over the reloaded version and is dirty', () => {
    const mine = run(
      loaded({ text: 'v1', targets: ['a1', 'a2'] }),
      { type: 'setBase', patch: { text: 'my edit' } },
      { type: 'setOverride', account: 'a1', override: { patch: { text: 'my own' }, options: { board: 'b' } } },
    )
    const snapshot = snapshotOf(mine)
    expect(Object.keys(snapshot.overrides)).toEqual(['a1'])

    const reloaded = reduce(mine, {
      type: 'load',
      post: postFixture({ text: 'theirs', version: 2, targets: ['a1', 'a2'] }),
      etag: '"v2-z"',
    })
    expect(isDirty(reloaded)).toBe(false)

    const back = reduce(reloaded, { type: 'reapply', snapshot })
    expect(back.base.text).toBe('my edit')
    expect(back.overrides.a1).toEqual({ patch: { text: 'my own' }, options: { board: 'b' } })
    expect(back.etag).toBe('"v2-z"')
    expect(isDirty(back)).toBe(true)
    expect(basePatch(back)).toEqual({ text: 'my edit' })
  })

  it('reapply keeps what the other tab saved in a field I did not touch', () => {
    const mine = run(loaded({ text: 'v1', tags: ['old'], targets: ['a1'] }), {
      type: 'setBase',
      patch: { tags: ['mine'] },
    })
    const snapshot = snapshotOf(mine)
    expect(snapshot.base).toEqual({ tags: ['mine'] })
    expect(snapshot.targets).toBeNull()

    const reloaded = reduce(mine, {
      type: 'load',
      post: postFixture({
        text: 'v1',
        tags: ['old'],
        link: 'https://theirs.example/',
        version: 2,
        targets: ['a1', 'a2'],
      }),
      etag: '"v2"',
    })
    const back = reduce(reloaded, { type: 'reapply', snapshot })

    expect(back.base.tags).toEqual(['mine'])
    expect(back.base.link).toBe('https://theirs.example/')
    expect(back.targets).toEqual(['a1', 'a2'])
    expect(basePatch(back)).toEqual({ tags: ['mine'] })
  })

  it('reapply also replays a removed override', () => {
    const withOverride = loaded({ targets: ['a1'], overrides: [serverOverride('a1', { text: 'x' })] })
    const mine = reduce(withOverride, { type: 'setOverride', account: 'a1', override: null })
    const snapshot = snapshotOf(mine)
    const back = reduce(withOverride, { type: 'reapply', snapshot })

    expect(back.overrides.a1).toBeUndefined()
    expect(changedOverrides(back).remove).toEqual(['a1'])
  })

  it('basePatch sends null to clear a link or a campaign and the whole media list when it changed', () => {
    const state = run(loaded({ link: 'https://x.example/', campaign_id: 'c1' }), {
      type: 'setBase',
      patch: { link: null, campaign_id: null, media: [{ media_id: 'm1', alt_text: 'cat' }] },
    })

    expect(basePatch(state)).toEqual({
      link: null,
      campaign_id: null,
      media: [{ media_id: 'm1', position: 0, alt_text: 'cat' }],
    })
  })
})
