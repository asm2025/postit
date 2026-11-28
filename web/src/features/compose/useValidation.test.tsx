import { act, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { accountFixture, postFixture } from '@/test/fixtures'
import { createTestClock } from '@/test/clock'
import { mockPostsServer } from '@/test/postsServer'
import { renderApp } from '@/test/render'
import { ComposerProvider, useComposer } from './ComposerProvider'
import { RECHECK_MS, useValidation } from './useValidation'

const bad = { valid: false, violations: [{ code: 'targets_required' as const }], targets: [] }
const good = { valid: true, violations: [], targets: [] }

function Probe() {
  const { dispatch } = useComposer()
  const v = useValidation()
  return (
    <div>
      <button
        onClick={() => {
          dispatch({ type: 'setBase', patch: { text: `edit ${String(Math.random())}` } })
        }}
      >
        edit
      </button>
      <button
        onClick={() => {
          dispatch({ type: 'setTargets', targets: ['a1'] })
          dispatch({
            type: 'setOverride',
            account: 'a1',
            override: { patch: { text: 'own' }, options: { board: 'b' } },
          })
        }}
      >
        target with override
      </button>
      <button onClick={() => void v.check()}>check</button>
      <output aria-label="result">
        {JSON.stringify({
          valid: v.result?.valid ?? null,
          violations: v.result?.violations.length ?? null,
          paused: v.pausedSeconds,
          checking: v.checking,
        })}
      </output>
    </div>
  )
}

const out = () =>
  JSON.parse(screen.getByLabelText('result').textContent) as {
    valid: boolean | null
    violations: number | null
    paused: number
    checking: boolean
  }

function setup(server: Parameters<typeof mockPostsServer>[0] = {}, post?: ReturnType<typeof postFixture>) {
  const clock = createTestClock(Date.parse('2030-01-01T00:00:00Z'))
  const s = mockPostsServer({ accounts: [accountFixture({ id: 'a1' })], ...server, post })
  renderApp(
    <ComposerProvider initial={post ? { post, etag: s.etag() } : undefined}>
      <Probe />
    </ComposerProvider>,
    { clock },
  )
  return { s, clock, user: userEvent.setup() }
}

const settle = async (clock: ReturnType<typeof createTestClock>, ms: number) => {
  await waitFor(() => {
    expect(clock.pending()).toBeGreaterThan(0)
  })
  act(() => {
    clock.advance(ms)
  })
}

describe('useValidation', () => {
  it('checks an unsaved draft with its overrides keyed by account', async () => {
    const { s, user } = setup()

    await user.click(await screen.findByRole('button', { name: 'target with override' }))
    await user.click(screen.getByRole('button', { name: 'check' }))

    await waitFor(() => {
      expect(s.calls.validates).toHaveLength(1)
    })
    expect(s.calls.validates[0]?.saved).toBe(false)
    expect(s.calls.validates[0]?.body).toMatchObject({
      targets: ['a1'],
      overrides: { a1: { patch: { text: 'own' }, options: { board: 'b' } } },
    })
    await waitFor(() => {
      expect(out().valid).toBe(true)
    })
  })

  it('checks a saved, clean post by its ID', async () => {
    const { s, user } = setup({}, postFixture({ id: 'p1', targets: ['a1'] }))

    await user.click(await screen.findByRole('button', { name: 'check' }))

    await waitFor(() => {
      expect(s.calls.validates).toHaveLength(1)
    })
    expect(s.calls.validates[0]).toEqual({ saved: true, body: {} })
  })

  it('does not check on its own before the first check', async () => {
    const { s, user, clock } = setup()

    await user.click(await screen.findByRole('button', { name: 'edit' }))
    act(() => {
      clock.advance(60_000)
    })

    expect(s.calls.validates).toHaveLength(0)
  })

  it('checks again 800 ms after the last change, once the first check has run', async () => {
    const { s, user, clock } = setup()
    await user.click(await screen.findByRole('button', { name: 'check' }))
    await waitFor(() => {
      expect(s.calls.validates).toHaveLength(1)
    })

    await user.click(screen.getByRole('button', { name: 'edit' }))
    await settle(clock, RECHECK_MS - 1)
    expect(s.calls.validates).toHaveLength(1)
    // Another change restarts the wait.
    await user.click(screen.getByRole('button', { name: 'edit' }))
    await settle(clock, RECHECK_MS - 1)
    expect(s.calls.validates).toHaveLength(1)
    await settle(clock, 1)

    await waitFor(() => {
      expect(s.calls.validates).toHaveLength(2)
    })
  })

  it('drops a late result for an older state', async () => {
    // The first answer is slow and says "bad"; the second is quick and says "good".
    const { s, user } = setup({ validations: [bad, good], validateDelays: [300, 0] })

    await user.click(await screen.findByRole('button', { name: 'check' }))
    await user.click(screen.getByRole('button', { name: 'check' }))

    await waitFor(() => {
      expect(s.calls.validates).toHaveLength(2)
    })
    await waitFor(() => {
      expect(out().valid).toBe(true)
    })
    await new Promise((resolve) => setTimeout(resolve, 400))
    expect(out().valid).toBe(true) // the slow, older answer arrived and was ignored
  })

  it('a 429 keeps the last result and pauses the automatic checks until Retry-After', async () => {
    const { s, user, clock } = setup({ validations: [bad] })
    await user.click(await screen.findByRole('button', { name: 'check' }))
    await waitFor(() => {
      expect(out().valid).toBe(false)
    })

    s.faults.validate.push({ status: 429, code: 'rate_limited', retryAfter: 30 })
    await user.click(screen.getByRole('button', { name: 'check' }))
    await waitFor(() => {
      expect(out().paused).toBe(30)
    })
    expect(out().valid).toBe(false) // the last result stays
    expect(s.calls.validates).toHaveLength(2)

    // A change while paused waits for the pause, not for 800 ms.
    await user.click(screen.getByRole('button', { name: 'edit' }))
    await settle(clock, RECHECK_MS)
    expect(s.calls.validates).toHaveLength(2)
    await settle(clock, 30_000)
    await waitFor(() => {
      expect(s.calls.validates).toHaveLength(3)
    })
  })

  it('a check held back by a 429 runs again once Retry-After has passed, with no change needed', async () => {
    const { s, user, clock } = setup({ validations: [bad, good] })
    await user.click(await screen.findByRole('button', { name: 'check' }))
    await waitFor(() => {
      expect(out().valid).toBe(false)
    })

    s.faults.validate.push({ status: 429, code: 'rate_limited', retryAfter: 5 })
    await user.click(screen.getByRole('button', { name: 'check' }))
    await waitFor(() => {
      expect(out().paused).toBe(5)
    })
    await settle(clock, 5_000)
    await waitFor(() => {
      expect(out().valid).toBe(true)
    })
    expect(s.calls.validates).toHaveLength(3)
  })
})
