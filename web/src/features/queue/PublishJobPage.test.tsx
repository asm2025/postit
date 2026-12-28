import { act, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { accountFixture, delegatedWorkspaceFixture, ownWorkspaceFixture } from '@/test/fixtures'
import { createTestClock } from '@/test/clock'
import { deliveryFixture, jobFixture, mockJobServer } from '@/test/jobsServer'
import { Shell } from '@/components/Shell'
import { pageRoutes } from '@/routes'
import { renderRouted } from '@/test/render'
import { pollInterval } from './jobQueries'
import { PublishJobPage } from './PublishJobPage'
import type { DeliveryState } from './deliveryStates'

const routes = [{ path: '/publish-jobs/:id', element: <PublishJobPage /> }]
const start = Date.parse('2036-05-01T00:00:00Z')

function setup(server: Parameters<typeof mockJobServer>[0] = {}, opts: Parameters<typeof renderRouted>[1] = {}) {
  const clock = createTestClock(start)
  const s = mockJobServer(server)
  const view = renderRouted(routes, { route: '/publish-jobs/j1', clock, ...opts })
  return { s, clock, user: userEvent.setup(), ...view }
}

const tick = async (clock: ReturnType<typeof createTestClock>, ms: number) => {
  await waitFor(() => {
    expect(clock.pending()).toBeGreaterThan(0)
  })
  act(() => {
    clock.advance(ms)
  })
}

describe('pollInterval', () => {
  it('is 5 s for the first minute, then 10 s, 20 s, and at most 30 s', () => {
    expect([0, 59_999, 60_000, 119_999, 120_000, 179_999, 180_000, 3_600_000].map(pollInterval)).toEqual([
      5_000, 5_000, 10_000, 10_000, 20_000, 20_000, 30_000, 30_000,
    ])
  })
})

describe('PublishJobPage polling', () => {
  it('polls while deliveries run and stops when all have ended', async () => {
    const { s, clock } = setup()
    await screen.findByText('Spring sale starts')
    expect(s.calls.gets).toBe(1)

    await tick(clock, 5_000)
    await waitFor(() => {
      expect(s.calls.gets).toBe(2)
    })

    s.update({ status: 'published', deliveries: [deliveryFixture({ state: 'published' })] })
    await tick(clock, 5_000)
    await waitFor(() => {
      expect(s.calls.gets).toBe(3)
    })
    // The job and its delivery both say so.
    expect(await screen.findAllByText('Published')).toHaveLength(2)

    // Nothing left to change: the clock can run on and nothing is read.
    act(() => {
      clock.advance(10 * 60_000)
    })
    await new Promise((resolve) => setTimeout(resolve, 50))
    expect(s.calls.gets).toBe(3)
  })

  it('backs off to 30 seconds', async () => {
    const { s, clock } = setup()
    await screen.findByText('Spring sale starts')
    // 5 s reads for the first minute (12 of them), then 10 s ×6, 20 s ×3.
    const waits = [...Array<number>(12).fill(5_000), ...Array<number>(6).fill(10_000), ...Array<number>(3).fill(20_000)]
    for (const [i, ms] of waits.entries()) {
      await tick(clock, ms)
      await waitFor(() => {
        expect(s.calls.gets).toBe(i + 2)
      })
    }
    const before = s.calls.gets

    await tick(clock, 29_999)
    await new Promise((resolve) => setTimeout(resolve, 50))
    expect(s.calls.gets).toBe(before)
    await tick(clock, 1)
    await waitFor(() => {
      expect(s.calls.gets).toBe(before + 1)
    })
  })

  it('a job scheduled for later does not poll until shortly before its time', async () => {
    const at = new Date(start + 10 * 60_000).toISOString()
    const { s, clock } = setup({
      job: jobFixture({ status: 'scheduled', scheduled_at: at, deliveries: [deliveryFixture({ state: 'pending' })] }),
    })
    await screen.findByText('Spring sale starts')

    await tick(clock, 7 * 60_000)
    await new Promise((resolve) => setTimeout(resolve, 50))
    expect(s.calls.gets).toBe(1)

    await tick(clock, 60_000) // 8 minutes in: two minutes before its time
    await waitFor(() => {
      expect(s.calls.gets).toBe(2)
    })
  })
})

describe('PublishJobPage', () => {
  it('shows the job, when it is due in the saved zone, and who started it', async () => {
    setup({
      job: jobFixture({ created_by: 'me', dry_run: true, native_schedule: true }),
    })

    const link = await screen.findByRole('link', { name: 'Spring sale starts' })
    expect(link).toHaveAttribute('href', '/compose/p1')
    expect(screen.getByText('Test run')).toBeInTheDocument()
    expect(screen.getByText('Held by the platform')).toBeInTheDocument()
    expect(screen.getByText(/Jun 1, 2036/)).toBeInTheDocument()
    expect(screen.getByText('You')).toBeInTheDocument()
  })

  it('holds the job page until preferences load instead of showing another zone first', async () => {
    let release!: () => void
    const gate = new Promise<void>((resolve) => {
      release = resolve
    })
    setup({ timezone: 'Europe/Paris', preferencesGate: gate })
    await new Promise((resolve) => setTimeout(resolve, 0))
    expect(screen.queryByText(/Jun 1, 2036/)).toBeNull()
    expect(screen.queryByText(/\bUTC\b/)).toBeNull()
    release()
    expect(await screen.findByText(/Jun 1, 2036/)).toBeInTheDocument()
    expect(screen.getByText(/11:30/)).toBeInTheDocument()
  })

  it('created by names the owner, a delegate, or someone with access', async () => {
    const owner = setup({ job: jobFixture({ created_by: 'dee' }), delegates: [{ id: 'dee', name: 'Dee Delegate' }] })
    expect(await screen.findByText('Dee Delegate')).toBeInTheDocument()
    owner.unmount()

    setup(
      { job: jobFixture({ created_by: 'someone-else' }) },
      {
        actAs: 'owner',
        workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner')],
      },
    )
    expect(await screen.findByText('Someone with access')).toBeInTheDocument()
  })

  it('every delivery state, park reason, and error class has a label', async () => {
    const states: DeliveryState[] = [
      'pending',
      'claimed',
      'in_flight',
      'processing',
      'outcome_unknown',
      'parked',
      'published',
      'failed',
      'dead_letter',
      'canceled',
      'simulated',
    ]
    const reasons = [
      'owner_disabled',
      'account_needs_reconnect',
      'platform_unavailable',
      'platform_disabled',
      'live_publish_disabled',
      'quota_exceeded',
      'outcome_unresolvable',
    ] as const
    const classes = [
      'retryable',
      'retry_after',
      'permanent',
      'needs_reconnect',
      'quota_exceeded',
      'ambiguous',
      'canceled',
    ]
    setup({
      job: jobFixture({
        deliveries: [
          ...states.map((state, i) => deliveryFixture({ id: `s${String(i)}`, state })),
          ...reasons.map((r, i) => deliveryFixture({ id: `r${String(i)}`, state: 'parked', parked_reason: r })),
          ...classes.map((c, i) =>
            deliveryFixture({ id: `c${String(i)}`, state: 'failed', last_error: { class: c, code: 'some_code' } }),
          ),
        ],
      }),
    })

    await screen.findByText('Spring sale starts')
    await screen.findAllByText('Waiting')
    const page = document.body.textContent
    expect(page).not.toMatch(/deliveryState\.|parkReason\.|parkHint\.|errorClass\./)
    expect(page).toContain('Outcome unknown')
    expect(page).toContain('It may or may not be live, and postit cannot tell.')
    expect(page).toContain('Check the account yourself, then mark what happened.')
    expect(page).toContain('Last error: Waiting to try again')
    expect(page).not.toContain('(some_code)')
  })

  it('a finished delivery shows no next try, and one that went out shows no old error', async () => {
    const next = '2026-12-20T12:00:00Z'
    setup({
      job: jobFixture({
        deliveries: [
          deliveryFixture({ id: 'c', state: 'canceled', next_attempt_at: next }),
          deliveryFixture({ id: 's', state: 'simulated', next_attempt_at: next }),
          deliveryFixture({ id: 'p', state: 'published', last_error: { class: 'ambiguous', code: 'outcome_unknown' } }),
          deliveryFixture({ id: 'w', state: 'pending', next_attempt_at: next }),
        ],
      }),
    })

    await screen.findByText('Spring sale starts')
    await screen.findAllByText('Waiting')
    expect(screen.getAllByText(/^Next try /)).toHaveLength(1)
    expect(screen.queryByText(/^Last error/)).not.toBeInTheDocument()
  })

  it('an unknown error class still shows the code', async () => {
    setup({
      job: jobFixture({
        deliveries: [deliveryFixture({ state: 'failed', last_error: { class: 'brand_new', code: 'odd' } })],
      }),
    })

    expect(await screen.findByText('Last error: Failed (odd)')).toBeInTheDocument()
  })

  it('a remote link opens in a new tab without leaking the opener, and a direct send shows its progress', async () => {
    setup({
      job: jobFixture({
        deliveries: [
          deliveryFixture({
            state: 'processing',
            remote_url: 'https://chirper.example/p/1',
            operation: 'direct',
            direct: { audience: 100, sent: 60, failed: 2, bounced: 1, skipped: 3, queued: 34 },
          }),
        ],
      }),
    })

    const link = await screen.findByRole('link', { name: 'See it on the platform' })
    expect(link).toHaveAttribute('target', '_blank')
    expect(link).toHaveAttribute('rel', 'noopener noreferrer')
    expect(screen.getByText('60 of 100 sent, 2 failed, 1 bounced, 3 skipped')).toBeInTheDocument()
  })

  it('a view-level grant sees no actions, and a limited one only the deliveries in its limit', async () => {
    const job = jobFixture({
      deliveries: [
        deliveryFixture({ id: 'd1', account_id: 'a1', state: 'failed' }),
        deliveryFixture({ id: 'd2', account_id: 'a2', state: 'failed' }),
      ],
      account_ids: ['a1', 'a2'],
    })
    const accounts = [
      accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' }),
      accountFixture({ id: 'a2', display_name: 'Café', platform: 'p1' }),
    ]
    const view = setup(
      { job, accounts },
      {
        actAs: 'owner',
        workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner', { level: 'view' })],
      },
    )
    await screen.findByText('Shop')
    expect(screen.queryByRole('button', { name: 'Try again' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Cancel job' })).toBeNull()
    view.unmount()

    setup(
      { job, accounts },
      {
        actAs: 'owner',
        workspaces: [
          ownWorkspaceFixture(),
          delegatedWorkspaceFixture('owner', { level: 'publish', all_accounts: false, account_ids: ['a1'] }),
        ],
      },
    )
    await screen.findByText('Shop')
    // Only the delivery inside the limit has actions.
    expect(await screen.findAllByRole('button', { name: 'Try again' })).toHaveLength(1)
  })

  describe.each(['ltr', 'rtl'] as const)('in %s', (dir) => {
    beforeEach(() => {
      document.documentElement.dir = dir
    })
    afterEach(() => {
      document.documentElement.dir = 'ltr'
    })

    it('renders with logical classes and names in their own direction', async () => {
      const { container } = setup()
      expect(await screen.findByText('Shop')).toHaveAttribute('dir', 'auto')
      expect(container.innerHTML).not.toMatch(/(^|\s)(left|right|ml|mr|pl|pr)-/)
    })
  })
})

describe('PublishJobPage job actions', () => {
  const scheduled = (over = {}) =>
    jobFixture({
      status: 'scheduled',
      scheduled_at: new Date(start + 3 * 3_600_000).toISOString(),
      deliveries: [deliveryFixture({ state: 'pending' })],
      ...over,
    })

  it('reschedules with If-Match from the job ETag and reads the job again for the next one', async () => {
    const { s, user } = setup({ job: scheduled() })
    const first = s.etag()
    await user.click(await screen.findByRole('button', { name: 'Change the time' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Date'), '2036-07-01')
    await user.type(within(dialog).getByLabelText('Time'), '10:00')
    s.update({ status: 'scheduled' }) // the server moves on while the dialog is open: a refetch will show it
    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))

    await waitFor(() => {
      expect(s.calls.patches).toHaveLength(1)
    })
    expect(s.calls.patches[0]).toEqual({ ifMatch: first, body: { at: { local: '2036-07-01T10:00:00', zone: 'UTC' } } })
    // The answer carried no ETag, so the job was read again.
    await waitFor(() => {
      expect(s.calls.gets).toBeGreaterThanOrEqual(2)
    })
  })

  it('retrying Move to… after a 412 sends the refreshed tag', async () => {
    const { s, user } = setup({ job: scheduled() })
    await screen.findByRole('button', { name: 'Change the time' })
    const first = s.etag()
    s.faults.patch.push({ status: 412, code: 'version_conflict' })
    await user.click(screen.getByRole('button', { name: 'Change the time' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Date'), '2036-07-01')
    await user.type(within(dialog).getByLabelText('Time'), '10:00')
    s.update({}) // someone else changed the job while the dialog is open: the server is at a new version
    const refreshed = s.etag()
    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))

    expect(await within(dialog).findByText('Someone else changed this. Reload and try again.')).toBeInTheDocument()
    await waitFor(() => {
      expect(s.calls.patches).toHaveLength(1)
    })
    expect(s.calls.patches[0]?.ifMatch).toBe(first)
    await waitFor(() => {
      expect(s.calls.gets).toBeGreaterThanOrEqual(2)
    })
    await waitFor(() => {
      expect(within(dialog).getByRole('button', { name: 'Move it' })).toBeEnabled()
    })
    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))
    await waitFor(() => {
      expect(s.calls.patches).toHaveLength(2)
    })
    expect(s.calls.patches[1]?.ifMatch).toBe(refreshed)
  })

  it('keeps Move to… open until the answer lands, so a refusal is seen', async () => {
    let release!: () => void
    const gate = new Promise<void>((resolve) => {
      release = resolve
    })
    const { s, user } = setup({ job: scheduled(), patchGate: gate })
    s.faults.patch.push({ status: 409, code: 'not_reschedulable' })
    await user.click(await screen.findByRole('button', { name: 'Change the time' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Date'), '2036-07-01')
    await user.type(within(dialog).getByLabelText('Time'), '10:00')
    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))
    await waitFor(() => {
      expect(s.calls.patches).toHaveLength(1)
    })
    expect(within(dialog).getByRole('button', { name: 'Cancel' })).toBeDisabled()
    await user.keyboard('{Escape}')
    expect(screen.getByRole('dialog')).toBeInTheDocument()

    release()
    expect(
      await within(dialog).findByText("This post has already started going out, so its time can't change."),
    ).toBeInTheDocument()
    await user.keyboard('{Escape}')
    await waitFor(() => {
      expect(screen.queryByRole('dialog')).toBeNull()
    })
  })

  it('shows which posts held by the platform kept their old time', async () => {
    const { s, user } = setup({ job: scheduled() })
    s.answers.moved = { moved: ['d1'], failed: ['d2', 'd3'] }
    await user.click(await screen.findByRole('button', { name: 'Change the time' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Date'), '2036-07-01')
    await user.type(within(dialog).getByLabelText('Time'), '10:00')
    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))

    expect(await screen.findByText('2 held by the platform kept their old time.')).toBeInTheDocument()
  })

  it('an ambiguous time asks for the offset', async () => {
    const { s, user } = setup({ job: scheduled() })
    await user.click(await screen.findByRole('button', { name: 'Change the time' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Date'), '2036-10-26')
    await user.type(within(dialog).getByLabelText('Time'), '02:30')
    // The server's answer carries the violation.
    const { server } = await import('@/test/server')
    const { http, HttpResponse } = await import('msw')
    const { API } = await import('@/test/fixtures')
    server.use(
      http.patch(`${API}/api/v1/publish-jobs/:id`, async ({ request }) => {
        s.calls.patches.push({ ifMatch: request.headers.get('If-Match'), body: await request.json() })
        if (s.calls.patches.length === 1) {
          return HttpResponse.json(
            {
              code: 'validation_failed',
              violations: [
                {
                  code: 'schedule_time_ambiguous',
                  params: { local: '2036-10-26T02:30:00', earliest_offset: '+02:00', latest_offset: '+01:00' },
                },
              ],
            },
            { status: 422, headers: { 'Content-Type': 'application/problem+json' } },
          )
        }
        return HttpResponse.json({ moved: ['d1'], failed: [] })
      }),
    )
    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))

    await user.click(await within(dialog).findByRole('button', { name: '+02:00' }))

    await waitFor(() => {
      expect(s.calls.patches.at(-1)?.body).toEqual({ at: '2036-10-26T02:30:00+02:00' })
    })
  })

  it('cancel job summarizes the report', async () => {
    const { s, user } = setup({
      job: jobFixture({
        deliveries: [
          deliveryFixture({ id: 'd1', state: 'pending' }),
          deliveryFixture({ id: 'd2', state: 'in_flight' }),
          deliveryFixture({ id: 'd3', state: 'outcome_unknown' }),
        ],
      }),
    })
    s.answers.cancelReport = { canceled: ['d1'], requested: ['d2'], not_cancelable: ['d3'] }

    await user.click(await screen.findByRole('button', { name: 'Cancel job' }))
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Cancel job' }))

    expect(await screen.findByText('1 canceled.')).toBeInTheDocument()
    expect(screen.getByText('1 will stop at its next safe point and may still go out.')).toBeInTheDocument()
    expect(screen.getByText('Its outcome is unknown: mark what happened instead.')).toBeInTheDocument()
  })
})

describe('PublishJobPage breadcrumb trail', () => {
  const shell = [{ element: <Shell />, children: pageRoutes }]
  const trail = () => screen.findByRole('navigation', { name: 'Breadcrumb' })

  it('leads from Queue while a delivery can still change', async () => {
    mockJobServer()
    renderRouted(shell, { route: '/publish-jobs/j1', clock: createTestClock(start) })
    await screen.findByText('Spring sale starts')
    const nav = await trail()
    expect(within(nav).getByRole('link', { name: 'Queue' })).toHaveAttribute('href', '/queue')
    expect(within(nav).getByText('Job')).toHaveAttribute('aria-current', 'page')
  })

  it('leads from History once the job has ended', async () => {
    mockJobServer({ job: jobFixture({ status: 'published', deliveries: [deliveryFixture({ state: 'published' })] }) })
    renderRouted(shell, { route: '/publish-jobs/j1', clock: createTestClock(start) })
    await screen.findByText('Spring sale starts')
    const nav = await trail()
    await waitFor(() => {
      expect(within(nav).getByRole('link', { name: 'History' })).toHaveAttribute('href', '/history')
    })
    expect(within(nav).queryByRole('link', { name: 'Queue' })).toBeNull()
  })

  it('moves from Queue to History when the job ends while the page polls, with one read per poll', async () => {
    const clock = createTestClock(start)
    const s = mockJobServer()
    renderRouted(shell, { route: '/publish-jobs/j1', clock })
    await screen.findByText('Spring sale starts')
    expect(s.calls.gets).toBe(1)
    expect(within(await trail()).getByRole('link', { name: 'Queue' })).toBeInTheDocument()

    s.update({ status: 'published', deliveries: [deliveryFixture({ state: 'published' })] })
    await tick(clock, 5_000)
    await waitFor(() => {
      expect(
        within(screen.getByRole('navigation', { name: 'Breadcrumb' })).getByRole('link', { name: 'History' }),
      ).toBeInTheDocument()
    })
    // The trail read the page's answer: the one poll is the only read since the first.
    expect(s.calls.gets).toBe(2)
  })
})
