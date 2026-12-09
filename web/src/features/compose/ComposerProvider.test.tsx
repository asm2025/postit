import { screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { ApiError } from '@/api/errors'
import { postFixture } from '@/test/fixtures'
import { mockPostsServer } from '@/test/postsServer'
import { renderApp } from '@/test/render'
import { ComposerProvider, useComposer } from './ComposerProvider'
import type { TaggedPost } from './queries'

function Probe() {
  const c = useComposer()
  return (
    <div>
      <button
        onClick={() => {
          c.dispatch({ type: 'setBase', patch: { text: 'edited' } })
        }}
      >
        edit text
      </button>
      <button
        onClick={() => {
          c.dispatch({
            type: 'setOverride',
            account: 'a1',
            override: { patch: { text: 'own' }, options: { board: 'b' } },
          })
        }}
      >
        override a1
      </button>
      <button
        onClick={() => {
          c.dispatch({ type: 'setOverride', account: 'a1', override: null })
        }}
      >
        remove override a1
      </button>
      <button
        onClick={() => {
          c.dispatch({ type: 'setTargets', targets: ['a1'] })
        }}
      >
        target a1
      </button>
      <button
        onClick={() => {
          c.dispatch({ type: 'setTargets', targets: [] })
        }}
      >
        untarget
      </button>
      <button onClick={() => void c.save()}>save</button>
      <button onClick={c.reapplyConflict}>reapply</button>
      <output aria-label="state">
        {JSON.stringify({
          dirty: c.dirty,
          etag: c.state.etag,
          text: c.state.base.text,
          postId: c.state.postId,
          overrides: Object.keys(c.state.overrides),
        })}
      </output>
      {c.conflict && <p>conflict kept: {c.conflict.base.text}</p>}
      {c.conflict &&
        Object.entries(c.conflict.overrides).map(([a, o]) => (
          <p key={a}>
            conflict override {a}: {o.patch.text}
          </p>
        ))}
      {c.saveError instanceof ApiError && <p>error: {c.saveError.code}</p>}
    </div>
  )
}

const state = () => JSON.parse(screen.getByLabelText('state').textContent) as Record<string, unknown>

function setup(over = {}) {
  const post = postFixture({ id: 'p1', text: 'v1', targets: ['a1'], ...over })
  const s = mockPostsServer({ post })
  const initial: TaggedPost = { post, etag: s.etag() }
  const view = renderApp(
    <ComposerProvider initial={initial}>
      <Probe />
    </ComposerProvider>,
  )
  return { s, ...view, user: userEvent.setup() }
}

describe('ComposerProvider save', () => {
  it('the first save of a new post creates it and keeps the answer', async () => {
    const s = mockPostsServer()
    const user = userEvent.setup()
    renderApp(
      <ComposerProvider>
        <Probe />
      </ComposerProvider>,
    )

    await user.click(await screen.findByRole('button', { name: 'edit text' }))
    await user.click(screen.getByRole('button', { name: 'save' }))

    await waitFor(() => {
      expect(s.calls.creates).toHaveLength(1)
    })
    expect(s.calls.creates[0]?.body).toMatchObject({ kind: 'post', text: 'edited', targets: [] })
    expect(s.calls.creates[0]?.ifMatch).toBeNull()
    await waitFor(() => {
      expect(state()).toMatchObject({ dirty: false, postId: 'p-new', etag: s.etag() })
    })
  })

  it('the next save patches only what changed, with If-Match from the ETag header', async () => {
    const { s, user } = setup()
    const first = s.etag()

    await user.click(await screen.findByRole('button', { name: 'edit text' }))
    await user.click(screen.getByRole('button', { name: 'save' }))

    await waitFor(() => {
      expect(s.calls.patches).toHaveLength(1)
    })
    expect(s.calls.patches[0]).toMatchObject({ id: 'p1', body: { text: 'edited' }, ifMatch: first })
    await waitFor(() => {
      expect(state()).toMatchObject({ dirty: false, etag: s.etag() })
    })
    expect(s.etag()).not.toBe(first)
  })

  it('changed overrides are put after the patch with the newer ETag, options top-level', async () => {
    const { s, user } = setup()
    const first = s.etag()

    await user.click(await screen.findByRole('button', { name: 'edit text' }))
    await user.click(screen.getByRole('button', { name: 'override a1' }))
    await user.click(screen.getByRole('button', { name: 'save' }))

    await waitFor(() => {
      expect(s.calls.puts).toHaveLength(1)
    })
    const afterPatch = `"v${String((s.current()?.version ?? 1) - 1)}-t${String((s.current()?.version ?? 1) - 1)}"`
    expect(s.calls.patches[0]?.ifMatch).toBe(first)
    expect(s.calls.puts[0]).toMatchObject({
      account: 'a1',
      ifMatch: afterPatch,
      body: { patch: { text: 'own' }, options: { board: 'b' } },
    })
    // The patch of an override never carries the options.
    expect((s.calls.puts[0]?.body as { patch: Record<string, unknown> }).patch).not.toHaveProperty('options')
    await waitFor(() => {
      expect(state()).toMatchObject({ dirty: false })
    })
  })

  it('an override failing after the patch resumes with only the override', async () => {
    const { s, user } = setup()
    s.faults.put.push({ status: 500, code: 'internal' })

    await user.click(await screen.findByRole('button', { name: 'edit text' }))
    await user.click(screen.getByRole('button', { name: 'override a1' }))
    await user.click(screen.getByRole('button', { name: 'save' }))
    expect(await screen.findByText('error: internal')).toBeInTheDocument()
    expect(s.calls.patches).toHaveLength(1)
    expect(state()).toMatchObject({ dirty: true })

    await user.click(screen.getByRole('button', { name: 'save' }))

    await waitFor(() => {
      expect(state()).toMatchObject({ dirty: false })
    })
    expect(s.calls.patches).toHaveLength(1) // the base was not sent again
    expect(s.calls.puts).toHaveLength(2)
    // The failed put changed nothing, so the retry carries the same ETag the first put did.
    expect(s.calls.puts[1]?.ifMatch).toBe(s.calls.puts[0]?.ifMatch)
  })

  it('removing a target whose override the server already dropped is not an error', async () => {
    const { s, user } = setup({
      overrides: [{ account_id: 'a1', patch: { text: 'own' }, options: {}, updated_at: 'x' }],
    })
    s.faults.overrideDelete.push({ status: 404, code: 'not_found' })

    await user.click(await screen.findByRole('button', { name: 'untarget' }))
    await user.click(screen.getByRole('button', { name: 'save' }))

    await waitFor(() => {
      expect(s.calls.overrideDeletes).toHaveLength(1)
    })
    await waitFor(() => {
      expect(state()).toMatchObject({ dirty: false })
    })
    expect(screen.queryByText(/^error:/)).toBeNull()
  })

  it('a locked post stops the save with the code and keeps the work', async () => {
    const { s, user } = setup()
    s.faults.patch.push({ status: 409, code: 'post_locked' })

    await user.click(await screen.findByRole('button', { name: 'edit text' }))
    await user.click(screen.getByRole('button', { name: 'save' }))

    expect(await screen.findByText('error: post_locked')).toBeInTheDocument()
    expect(state()).toMatchObject({ dirty: true, text: 'edited' })
  })

  it('a conflict reloads the post and keeps the unsaved text and overrides', async () => {
    const { s, user } = setup()
    await user.click(await screen.findByRole('button', { name: 'edit text' }))
    await user.click(screen.getByRole('button', { name: 'override a1' }))
    s.externalEdit({ text: 'theirs' })

    await user.click(screen.getByRole('button', { name: 'save' }))

    expect(await screen.findByText('conflict kept: edited')).toBeInTheDocument()
    expect(screen.getByText('conflict override a1: own')).toBeInTheDocument()
    await waitFor(() => {
      expect(state()).toMatchObject({ dirty: false, text: 'theirs', etag: s.etag() })
    })
    expect(s.calls.puts).toHaveLength(0) // nothing was resent blindly
    expect(s.calls.patches).toHaveLength(1)
  })

  it('reapplying my changes and saving sends them with the new ETag', async () => {
    const { s, user } = setup()
    await user.click(await screen.findByRole('button', { name: 'edit text' }))
    await user.click(screen.getByRole('button', { name: 'override a1' }))
    s.externalEdit({ text: 'theirs' })
    await user.click(screen.getByRole('button', { name: 'save' }))
    await screen.findByText('conflict kept: edited')
    const reloaded = s.etag()

    await user.click(screen.getByRole('button', { name: 'reapply' }))
    expect(state()).toMatchObject({ dirty: true, text: 'edited' })
    expect(screen.queryByText(/^conflict kept/)).toBeNull()
    await user.click(screen.getByRole('button', { name: 'save' }))

    await waitFor(() => {
      expect(s.calls.puts).toHaveLength(1)
    })
    expect(s.calls.patches[1]).toMatchObject({ body: { text: 'edited' }, ifMatch: reloaded })
    await waitFor(() => {
      expect(state()).toMatchObject({ dirty: false })
    })
  })
})

describe('ComposerProvider kept drafts and blockers', () => {
  function ScratchProbe() {
    const c = useComposer()
    return (
      <div>
        <button
          onClick={() => {
            c.keepDrafts('k:a1', { account: 'a1', value: 'mine', fits: (s) => s.base.text === 'v1' })
            c.setBlocker('k:a1', 'unfinished', 'a1')
          }}
        >
          keep
        </button>
        <button
          onClick={() => {
            c.dispatch({ type: 'setTargets', targets: [] })
          }}
        >
          untarget
        </button>
        <button
          onClick={() => {
            c.keepDrafts('k:a1', { account: 'a1', value: 'mine', fits: (s) => !('a1' in s.overrides) })
            c.setBlocker('k:a1', 'unfinished', 'a1')
          }}
        >
          keep until overridden
        </button>
        <button
          onClick={() => {
            c.dispatch({ type: 'setOverride', account: 'a1', override: { patch: { text: 'own' }, options: {} } })
          }}
        >
          override a1
        </button>
        <button onClick={() => void c.reload()}>reload</button>
        <output aria-label="scratch">
          {JSON.stringify({ kept: c.draftsFor('k:a1') ?? null, blockers: c.blockers, version: c.state.version })}
        </output>
      </div>
    )
  }
  const scratch = () =>
    JSON.parse(screen.getByLabelText('scratch').textContent) as {
      kept: unknown
      blockers: { key: string; reason: string }[]
      version: number
    }

  function setupScratch() {
    const post = postFixture({ id: 'p1', text: 'v1', targets: ['a1'] })
    const s = mockPostsServer({ post })
    renderApp(
      <ComposerProvider initial={{ post, etag: s.etag() }}>
        <ScratchProbe />
      </ComposerProvider>,
    )
    return { s, user: userEvent.setup() }
  }

  it('kept drafts and their blocker go when the target leaves the post', async () => {
    const { user } = setupScratch()

    await user.click(await screen.findByRole('button', { name: 'keep' }))
    expect(scratch()).toMatchObject({ kept: 'mine', blockers: [{ key: 'k:a1', reason: 'unfinished' }] })
    await user.click(screen.getByRole('button', { name: 'untarget' }))

    await waitFor(() => {
      expect(scratch()).toMatchObject({ kept: null, blockers: [] })
    })
  })

  it('any change they no longer fit drops them, not only a reload', async () => {
    const { user } = setupScratch()

    await user.click(await screen.findByRole('button', { name: 'keep until overridden' }))
    expect(scratch()).toMatchObject({ kept: 'mine', blockers: [{ key: 'k:a1' }] })
    await user.click(screen.getByRole('button', { name: 'override a1' }))

    await waitFor(() => {
      expect(scratch()).toMatchObject({ kept: null, blockers: [] })
    })
  })

  it('a reload whose content they no longer fit drops them; one they still fit keeps them', async () => {
    const { s, user } = setupScratch()

    await user.click(await screen.findByRole('button', { name: 'keep' }))
    await user.click(screen.getByRole('button', { name: 'reload' }))
    await waitFor(() => {
      expect(s.calls.gets).toBe(1)
    })
    expect(scratch()).toMatchObject({ kept: 'mine', blockers: [{ key: 'k:a1' }] })

    s.externalEdit({ text: 'theirs' })
    await user.click(screen.getByRole('button', { name: 'reload' }))
    await waitFor(() => {
      expect(scratch()).toMatchObject({ kept: null, blockers: [], version: 2 })
    })
  })
})
