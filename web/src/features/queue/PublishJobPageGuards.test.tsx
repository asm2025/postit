import { act, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { accountFixture, API, delegatedWorkspaceFixture, ownWorkspaceFixture } from '@/test/fixtures'
import { createTestClock } from '@/test/clock'
import { deliveryFixture, jobFixture, mockJobServer } from '@/test/jobsServer'
import { renderRouted } from '@/test/render'
import { server } from '@/test/server'
import { PublishJobPage } from './PublishJobPage'

const routes = [{ path: '/publish-jobs/:id', element: <PublishJobPage /> }]
const start = Date.parse('2036-05-01T00:00:00Z')
const MAX_TIMER = 2 ** 31 - 1

describe('PublishJobPage guards', () => {
  it('a job scheduled months ahead never asks a timer for more than it can count', async () => {
    const clock = createTestClock(start)
    mockJobServer({
      job: jobFixture({
        status: 'scheduled',
        scheduled_at: new Date(start + 40 * 86_400_000).toISOString(),
        deliveries: [deliveryFixture({ state: 'pending' })],
      }),
    })
    renderRouted(routes, { route: '/publish-jobs/j1', clock })
    await screen.findByText('Spring sale starts')
    await waitFor(() => {
      expect(clock.intervals.length).toBeGreaterThan(0)
    })

    expect(Math.max(...clock.intervals)).toBeLessThanOrEqual(MAX_TIMER)
  })

  it('a refused reschedule reads the job again, once', async () => {
    const clock = createTestClock(start)
    const s = mockJobServer({
      job: jobFixture({
        status: 'scheduled',
        scheduled_at: new Date(start + 3 * 3_600_000).toISOString(),
        deliveries: [deliveryFixture({ state: 'pending' })],
      }),
    })
    s.faults.patch.push({ status: 409, code: 'not_reschedulable' })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/publish-jobs/j1', clock })
    await user.click(await screen.findByRole('button', { name: 'Change the time' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Date'), '2036-07-01')
    await user.type(within(dialog).getByLabelText('Time'), '10:00')
    const before = s.calls.gets
    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))

    expect(
      await within(dialog).findByText("This post has already started going out, so its time can't change."),
    ).toBeInTheDocument()
    await waitFor(() => {
      expect(s.calls.gets).toBe(before + 1)
    })
    await new Promise((resolve) => setTimeout(resolve, 50))
    expect(s.calls.gets).toBe(before + 1)
  })

  it('a job that is not there says so in its own words', async () => {
    mockJobServer()
    server.use(
      http.get(`${API}/api/v1/publish-jobs/:id`, () =>
        HttpResponse.json(
          { code: 'not_found' },
          { status: 404, headers: { 'Content-Type': 'application/problem+json' } },
        ),
      ),
    )
    renderRouted(routes, { route: '/publish-jobs/j1' })

    expect(await screen.findByText('That job no longer exists.')).toBeInTheDocument()
  })

  it('a limited delegate is not offered actions on the whole job, only on their own deliveries', async () => {
    mockJobServer({
      accounts: [accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' })],
      job: jobFixture({
        status: 'scheduled',
        scheduled_at: '2036-06-01T09:30:00Z',
        // The server shows a limited delegate only the deliveries in their limit.
        deliveries: [deliveryFixture({ id: 'd1', account_id: 'a1', state: 'failed' })],
      }),
    })
    renderRouted(routes, {
      route: '/publish-jobs/j1',
      actAs: 'owner',
      workspaces: [
        ownWorkspaceFixture(),
        delegatedWorkspaceFixture('owner', { level: 'publish', all_accounts: false, account_ids: ['a1'] }),
      ],
    })

    await screen.findByText('Shop')
    expect(screen.queryByRole('button', { name: 'Change the time' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Cancel job' })).toBeNull()
    expect(screen.getByRole('button', { name: 'Try again' })).toBeInTheDocument()
  })

  it('stays quiet when nothing moves', async () => {
    const clock = createTestClock(start)
    const s = mockJobServer({ job: jobFixture({ deliveries: [deliveryFixture({ state: 'published' })] }) })
    renderRouted(routes, { route: '/publish-jobs/j1', clock })
    await screen.findByText('Spring sale starts')

    act(() => {
      clock.advance(10 * 60_000)
    })
    await new Promise((resolve) => setTimeout(resolve, 50))
    expect(s.calls.gets).toBe(1)
  })
})
