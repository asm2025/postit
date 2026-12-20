import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import {
  accountFixture,
  API,
  delegatedWorkspaceFixture,
  ownWorkspaceFixture,
  platformFixture,
  preferencesFixture,
} from '@/test/fixtures'
import { renderRouted } from '@/test/render'
import { server } from '@/test/server'
import { HistoryPage } from './HistoryPage'
import type { JobStatus, PublishJobSummary } from './queries'
import { QueuePage } from './QueuePage'

const job = (over: Partial<PublishJobSummary> = {}): PublishJobSummary => ({
  id: 'j1',
  post_id: 'p1',
  post_version: 1,
  scheduled_at: '2036-06-01T09:30:00Z',
  native_schedule: false,
  dry_run: false,
  status: 'scheduled',
  version: 1,
  created_at: '2030-01-01T00:00:00Z',
  text_head: 'Spring sale starts',
  campaign_id: null,
  account_ids: ['a1'],
  ...over,
})

/** A publish-jobs backend that records the queries it is asked and answers `rows`. */
function mockJobs(rows: PublishJobSummary[], total = rows.length) {
  const asked: URLSearchParams[] = []
  server.use(
    http.get(`${API}/api/v1/publish-jobs`, ({ request }) => {
      asked.push(new URL(request.url).searchParams)
      return HttpResponse.json({ data: rows, page: 1, page_size: 20, total })
    }),
    http.get(`${API}/api/v1/accounts`, () =>
      HttpResponse.json({
        data: [
          accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' }),
          accountFixture({ id: 'a2', display_name: 'Café', platform: 'p2' }),
        ],
        page: 1,
        page_size: 100,
        total: 2,
      }),
    ),
    http.get(`${API}/api/v1/platforms`, () =>
      HttpResponse.json([platformFixture('p1', 'Chirper'), platformFixture('p2', 'Pixelfed')]),
    ),
    http.get(`${API}/api/v1/platforms/:id/icon`, () => new HttpResponse(null, { status: 404 })),
    http.get(`${API}/api/v1/campaigns`, () =>
      HttpResponse.json({
        data: [
          {
            id: 'c1',
            name: 'Spring',
            archived: false,
            color: '#0091FF',
            created_at: 'x',
            updated_at: 'x',
          },
        ],
        page: 1,
        page_size: 100,
        total: 1,
      }),
    ),
  )
  return asked
}

const routes = [
  { path: '/queue', element: <QueuePage /> },
  { path: '/history', element: <HistoryPage /> },
]

describe('QueuePage', () => {
  it('asks for the open phase', async () => {
    const asked = mockJobs([job()])
    renderRouted(routes, { route: '/queue' })

    await screen.findByRole('link', { name: 'Spring sale starts' })

    expect(asked[0]?.get('phase')).toBe('open')
  })

  it('shows the first line, the accounts, the time in the saved zone, and the status', async () => {
    mockJobs([job({ campaign_id: 'c1', account_ids: ['a1', 'a2'] })])
    server.use(
      http.get(`${API}/api/v1/me/preferences`, () =>
        HttpResponse.json(preferencesFixture({ timezone: 'America/New_York' })),
      ),
    )
    renderRouted(routes, { route: '/queue' })

    const link = await screen.findByRole('link', { name: 'Spring sale starts' })
    expect(link).toHaveAttribute('href', '/publish-jobs/j1')
    expect(within(link).getByText('Spring sale starts')).toHaveAttribute('dir', 'auto')
    const row = link.closest('tr') as HTMLElement
    expect(within(row).getByText('Shop')).toBeInTheDocument() // the account, for screen readers
    expect(within(row).getByText('Café')).toBeInTheDocument()
    expect(within(row).getByText('Scheduled')).toBeInTheDocument()
    expect(await within(row).findByText('Spring')).toBeInTheDocument()
    // The saved zone is named, so the time never reads as the browser's.
    expect(await within(row).findByText('Jun 1, 2036, 5:30 AM EDT')).toBeInTheDocument()
  })

  it('shows "No text" for a post with no first line, and a test run badge', async () => {
    mockJobs([job({ text_head: '', dry_run: true })])
    renderRouted(routes, { route: '/queue' })

    expect(await screen.findByRole('link', { name: 'No text' })).toBeInTheDocument()
    expect(screen.getByText('Test run')).toBeInTheDocument()
  })

  it('offers to compose a post when the queue is empty, to people who can edit', async () => {
    mockJobs([])
    const owner = renderRouted(routes, { route: '/queue' })
    expect(await screen.findByRole('link', { name: 'Compose a post' })).toHaveAttribute('href', '/compose/new')
    owner.unmount()

    mockJobs([])
    renderRouted(routes, {
      route: '/queue',
      actAs: 'owner-1',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'view' })],
    })
    expect(await screen.findByText('Nothing is waiting to go out.')).toBeInTheDocument()
    expect(screen.queryByRole('link', { name: 'Compose a post' })).toBeNull()
  })

  it('filters live in the URL, narrow the query, and send the list back to page 1', async () => {
    const asked = mockJobs([job()])
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/queue?page=3' })
    await screen.findByRole('link', { name: 'Spring sale starts' })

    await user.click(screen.getByRole('combobox', { name: 'Status' }))
    await user.click(await screen.findByRole('option', { name: 'Publishing' }))
    await user.click(screen.getByRole('combobox', { name: 'Runs' }))
    await user.click(await screen.findByRole('option', { name: 'Test runs only' }))

    await waitFor(() => {
      const last = asked.at(-1)
      expect(last?.get('status')).toBe('publishing')
      expect(last?.get('dry_run')).toBe('true')
      expect(last?.get('page')).toBe('1')
    })
    expect(router.state.location.search).toContain('status=publishing')
    expect(router.state.location.search).toContain('tests=only')
    expect(router.state.location.search).not.toContain('page=3')
  })

  it('offers only the statuses of its phase', async () => {
    mockJobs([job()])
    const user = userEvent.setup()
    renderRouted(routes, { route: '/queue' })
    await screen.findByRole('link', { name: 'Spring sale starts' })

    await user.click(screen.getByRole('combobox', { name: 'Status' }))

    expect(await screen.findByRole('option', { name: 'Scheduled' })).toBeInTheDocument()
    expect(screen.queryByRole('option', { name: 'Published' })).toBeNull()
  })

  it('a post filter shows a chip that clears it', async () => {
    const asked = mockJobs([job()])
    const user = userEvent.setup()
    renderRouted(routes, { route: '/queue?post=p9' })
    await screen.findByRole('link', { name: 'Spring sale starts' })
    expect(asked[0]?.get('post_id')).toBe('p9')

    await user.click(screen.getByRole('button', { name: 'Show all posts' }))

    await waitFor(() => {
      expect(asked.at(-1)?.get('post_id')).toBeNull()
    })
    expect(screen.queryByRole('button', { name: 'Show all posts' })).toBeNull()
  })

  it('a limited delegate sees only the account badges the server sends', async () => {
    mockJobs([job({ account_ids: ['a2'] })])
    renderRouted(routes, {
      route: '/queue',
      actAs: 'owner-1',
      workspaces: [
        ownWorkspaceFixture(),
        delegatedWorkspaceFixture('owner-1', { all_accounts: false, account_ids: ['a2'] }),
      ],
    })

    const link = await screen.findByRole('link', { name: 'Spring sale starts' })
    const row = link.closest('tr') as HTMLElement
    expect(within(row).getByText('Café')).toBeInTheDocument()
    expect(within(row).queryByText('Shop')).toBeNull()
  })

  describe.each(['ltr', 'rtl'] as const)('in %s', (dir) => {
    beforeEach(() => {
      document.documentElement.dir = dir
    })
    afterEach(() => {
      document.documentElement.dir = 'ltr'
    })

    it('renders with logical classes', async () => {
      mockJobs([job()])
      const { container } = renderRouted(routes, { route: '/queue' })
      await screen.findByRole('link', { name: 'Spring sale starts' })

      expect(container.innerHTML).not.toMatch(/(^|\s)(left|right|ml|mr|pl|pr)-/)
    })
  })
})

describe('HistoryPage', () => {
  it('asks for the finished phase', async () => {
    const asked = mockJobs([job({ status: 'published' })])
    renderRouted(routes, { route: '/history' })

    await screen.findByRole('link', { name: 'Spring sale starts' })

    expect(asked[0]?.get('phase')).toBe('finished')
  })

  it('every job status has a label', async () => {
    const statuses: JobStatus[] = ['scheduled', 'publishing', 'published', 'canceled', 'failed', 'partial']
    mockJobs(statuses.map((status, i) => job({ id: `j${String(i)}`, status, text_head: status })))
    renderRouted(routes, { route: '/history' })
    await screen.findByRole('link', { name: 'published' })

    const labels = statuses.map((s) => {
      const row = screen.getByRole('link', { name: s }).closest('tr') as HTMLElement
      return within(row).getAllByText(/./).at(-1)?.textContent
    })
    expect(labels.every((l) => l && !l.includes('jobStatus'))).toBe(true)
    expect(screen.getByText('Partly published')).toBeInTheDocument()
    expect(screen.getByText('Canceled')).toBeInTheDocument()
  })

  it('says when nothing has gone out', async () => {
    mockJobs([])
    renderRouted(routes, { route: '/history' })

    expect(await screen.findByText('Nothing has gone out yet.')).toBeInTheDocument()
  })
})
