import { screen, within } from '@testing-library/react'
import { http, HttpResponse } from 'msw'
import { Route, Routes } from 'react-router'
import { aiDelegateProviderFixture, aiModelFixture, aiOwnerProviderFixture, aiPresetFixture } from '@/test/aiFixtures'
import { API, delegatedWorkspaceFixture, ownWorkspaceFixture } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { ProvidersPage } from './ProvidersPage'
import { RequireAi } from './RequireAi'

const OWNER = '00000000-0000-7000-8000-0000000000aa'

function app() {
  return (
    <Routes>
      <Route element={<RequireAi />}>
        <Route path="/ai" element={<ProvidersPage />} />
      </Route>
    </Routes>
  )
}

function mock(providers: unknown[]) {
  server.use(
    http.get(`${API}/api/v1/ai/presets`, () =>
      HttpResponse.json([aiPresetFixture({ key: 'hosted-one', name: 'Hosted One' })]),
    ),
    http.get(`${API}/api/v1/ai/providers`, () => HttpResponse.json(providers)),
  )
}

const acting = (level: 'view' | 'edit' | 'publish') => ({
  actAs: OWNER,
  workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER, { level })],
})

describe('ProvidersPage', () => {
  it('owner sees actions', async () => {
    mock([
      aiOwnerProviderFixture({
        id: 'p-1',
        name: 'Mine',
        is_default: true,
        models: [aiModelFixture(), aiModelFixture({ id: 'm2' })],
      }),
      aiOwnerProviderFixture({ id: 'p-2', name: 'Second', is_default: false, has_key: false, preset: 'custom' }),
    ])
    renderApp(null, { routes: app(), route: '/ai' })
    const table = await screen.findByRole('table', { name: 'AI providers' })
    expect(within(table).getByRole('link', { name: 'Mine' })).toHaveAttribute('href', '/ai/p-1')
    expect(within(table).getByRole('link', { name: 'Second' })).toHaveAttribute('href', '/ai/p-2')
    const rows = within(table).getAllByRole('row')
    expect(within(rows[1]).getByText('Hosted One')).toBeInTheDocument()
    expect(within(rows[1]).getByText('Default')).toBeInTheDocument()
    expect(within(rows[1]).getByText('2')).toBeInTheDocument()
    expect(within(rows[2]).getByText('Custom provider')).toBeInTheDocument()
    expect(within(rows[2]).queryByText('Default')).toBeNull()
    expect(screen.getByRole('link', { name: 'Add provider' })).toHaveAttribute('href', '/ai/new')
    expect(screen.getByRole('link', { name: 'Generation history' })).toHaveAttribute('href', '/ai/history')
  })

  it('edit delegate sees names and models only', async () => {
    mock([
      aiDelegateProviderFixture({
        id: 'p-1',
        name: 'Shared AI',
        models: [aiModelFixture({ id: 'writer-1' }), aiModelFixture({ id: 'writer-2' })],
      }),
    ])
    renderApp(null, { routes: app(), route: '/ai', ...acting('edit') })
    const table = await screen.findByRole('table', { name: 'AI providers' })
    expect(within(table).getByText('Shared AI')).toBeInTheDocument()
    expect(within(table).getByText(/writer-1/)).toBeInTheDocument()
    expect(within(table).getByText(/writer-2/)).toBeInTheDocument()
    expect(within(table).queryByRole('link')).toBeNull()
    expect(screen.getByText('The workspace owner manages these providers.')).toBeInTheDocument()
    expect(screen.queryByRole('link', { name: 'Add provider' })).toBeNull()
    expect(screen.queryByRole('link', { name: 'Generation history' })).toBeNull()
  })

  it('empty state differs for owner and delegate', async () => {
    mock([])
    const { unmount } = renderApp(null, { routes: app(), route: '/ai' })
    expect(await screen.findByText('Add an AI provider to draft posts with AI')).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Add provider' })).toBeInTheDocument()
    unmount()
    mock([])
    renderApp(null, { routes: app(), route: '/ai', ...acting('edit') })
    expect(await screen.findByText('The owner has not added an AI provider yet')).toBeInTheDocument()
    expect(screen.queryByRole('link', { name: 'Add provider' })).toBeNull()
  })

  it('a view delegate is told it needs edit access and nothing is requested', async () => {
    let asked = 0
    mock([])
    server.use(
      http.get(`${API}/api/v1/ai/providers`, () => {
        asked += 1
        return HttpResponse.json([])
      }),
    )
    renderApp(null, { routes: app(), route: '/ai', ...acting('view') })
    expect(await screen.findByText('You need edit access to see AI providers.')).toBeInTheDocument()
    expect(asked).toBe(0)
  })

  it('without AI on the server /ai is not found', async () => {
    // The default handler answers presets with 404, as a server built without AI does.
    renderApp(null, { routes: app(), route: '/ai' })
    expect(await screen.findByText('AI drafting is not available on this server.')).toBeInTheDocument()
    expect(screen.queryByRole('table')).toBeNull()
  })

  it('shows provider names as the user wrote them', async () => {
    document.documentElement.dir = 'rtl'
    mock([aiOwnerProviderFixture({ id: 'p-1', name: 'مزود' })])
    renderApp(null, { routes: app(), route: '/ai' })
    const link = await screen.findByRole('link', { name: 'مزود' })
    expect(link.querySelector('bdi')).toHaveAttribute('dir', 'auto')
    document.documentElement.dir = 'ltr'
  })
})
