import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { API, delegatedWorkspaceFixture, ownWorkspaceFixture } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { CampaignsPage } from './CampaignsPage'
import type { Campaign } from './queries'

const campaign = (over: Partial<Campaign> = {}): Campaign => ({
  id: 'c1',
  name: 'Spring sale',
  archived: false,
  color: '#0091FF',
  starts_on: '2030-03-01',
  ends_on: '2030-03-31',
  created_at: '2030-01-01T00:00:00Z',
  updated_at: '2030-01-01T00:00:00Z',
  ...over,
})

/** A campaigns backend: lists what `rows` holds (archived ones only when asked), records writes. */
function mockCampaigns(rows: Campaign[]) {
  const calls = {
    posts: [] as unknown[],
    patches: [] as { id: string; body: unknown }[],
    deleted: [] as string[],
    queries: [] as string[],
  }
  server.use(
    http.get(`${API}/api/v1/campaigns`, ({ request }) => {
      const url = new URL(request.url)
      calls.queries.push(url.search)
      const visible = rows.filter((c) => url.searchParams.get('include_archived') === 'true' || !c.archived)
      return HttpResponse.json({ data: visible, page: 1, page_size: 20, total: visible.length })
    }),
    http.post(`${API}/api/v1/campaigns`, async ({ request }) => {
      const body = (await request.json()) as Record<string, unknown>
      calls.posts.push(body)
      return HttpResponse.json(campaign({ id: 'new', ...(body as Partial<Campaign>) }), { status: 201 })
    }),
    http.patch(`${API}/api/v1/campaigns/:id`, async ({ request, params }) => {
      const body = (await request.json()) as Record<string, unknown>
      calls.patches.push({ id: String(params.id), body })
      const row = rows.find((c) => c.id === params.id)
      if (row) Object.assign(row, body)
      return HttpResponse.json(row ?? campaign())
    }),
    http.delete(`${API}/api/v1/campaigns/:id`, ({ params }) => {
      calls.deleted.push(String(params.id))
      return new HttpResponse(null, { status: 204 })
    }),
  )
  return calls
}

describe('CampaignsPage', () => {
  it('creates a campaign with dates and a color', async () => {
    const calls = mockCampaigns([])
    const user = userEvent.setup()
    renderApp(<CampaignsPage />)

    await user.click(await screen.findByRole('button', { name: 'New campaign' }))
    await user.type(screen.getByLabelText('Name'), 'Launch')
    await user.type(screen.getByLabelText('Starts on'), '2030-05-01')
    await user.type(screen.getByLabelText('Ends on'), '2030-05-31')
    await user.click(screen.getByRole('radio', { name: 'Violet' }))
    await user.click(screen.getByRole('button', { name: 'Save' }))

    await waitFor(() => {
      expect(calls.posts).toEqual([
        { name: 'Launch', starts_on: '2030-05-01', ends_on: '2030-05-31', color: '#6E56CF' },
      ])
    })
  })

  it('an end before the start marks the end date', async () => {
    mockCampaigns([])
    server.use(
      http.post(`${API}/api/v1/campaigns`, () =>
        HttpResponse.json(
          { code: 'validation_failed', field: 'ends_on' },
          { status: 422, headers: { 'Content-Type': 'application/problem+json' } },
        ),
      ),
    )
    const user = userEvent.setup()
    renderApp(<CampaignsPage />)

    await user.click(await screen.findByRole('button', { name: 'New campaign' }))
    await user.type(screen.getByLabelText('Name'), 'Backwards')
    await user.type(screen.getByLabelText('Starts on'), '2030-05-31')
    await user.type(screen.getByLabelText('Ends on'), '2030-05-01')
    await user.click(screen.getByRole('button', { name: 'Save' }))

    expect(await screen.findByText("The end date can't be before the start date.")).toBeInTheDocument()
    expect(screen.getByLabelText('Ends on')).toHaveAttribute('aria-invalid', 'true')
  })

  it('an edit sends only the fields that changed, and null clears a date', async () => {
    const calls = mockCampaigns([campaign()])
    const user = userEvent.setup()
    renderApp(<CampaignsPage />)

    await user.click(await screen.findByRole('button', { name: 'Edit Spring sale' }))
    await user.clear(screen.getByLabelText('Ends on'))
    await user.click(screen.getByRole('button', { name: 'Save' }))

    await waitFor(() => {
      expect(calls.patches).toEqual([{ id: 'c1', body: { ends_on: null } }])
    })
  })

  it('archive hides it from the default list, and show archived brings it back', async () => {
    const calls = mockCampaigns([campaign()])
    const user = userEvent.setup()
    renderApp(<CampaignsPage />)

    await user.click(await screen.findByRole('button', { name: 'Archive Spring sale' }))
    await waitFor(() => {
      expect(calls.patches).toEqual([{ id: 'c1', body: { archived: true } }])
    })
    await waitFor(() => {
      expect(screen.queryByText('Spring sale')).toBeNull()
    })
    expect(calls.queries[0]).toContain('include_archived=false')

    await user.click(screen.getByRole('switch', { name: 'Show archived' }))
    expect(await screen.findByText('Spring sale')).toBeInTheDocument()
    expect(screen.getByText('Archived')).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Restore Spring sale' })).toBeInTheDocument()
  })

  it('delete asks and explains that posts stay', async () => {
    const calls = mockCampaigns([campaign()])
    const user = userEvent.setup()
    renderApp(<CampaignsPage />)

    await user.click(await screen.findByRole('button', { name: 'Delete Spring sale' }))
    const dialog = await screen.findByRole('alertdialog')
    expect(within(dialog).getByText(/Posts in this campaign stay; they just leave it\./)).toBeInTheDocument()
    expect(calls.deleted).toEqual([])
    await user.click(within(dialog).getByRole('button', { name: 'Delete' }))

    await waitFor(() => {
      expect(calls.deleted).toEqual(['c1'])
    })
  })

  it('a view-level grant sees no edit actions', async () => {
    mockCampaigns([campaign()])
    renderApp(<CampaignsPage />, {
      actAs: 'owner-1',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'view' })],
    })

    expect(await screen.findByText('Spring sale')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'New campaign' })).toBeNull()
    expect(screen.queryByRole('button', { name: /^Edit / })).toBeNull()
    expect(screen.queryByRole('button', { name: /^Archive / })).toBeNull()
    expect(screen.queryByRole('button', { name: /^Delete / })).toBeNull()
  })

  it('shows a name in its own direction', async () => {
    mockCampaigns([campaign({ name: 'حملة الربيع' })])
    renderApp(<CampaignsPage />)

    expect(await screen.findByText('حملة الربيع')).toHaveAttribute('dir', 'auto')
  })
})
