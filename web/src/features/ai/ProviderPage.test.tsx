import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { useEffect } from 'react'
import { Route, Routes, useLocation, useNavigate } from 'react-router'
import { vi } from 'vitest'
import { aiModelFixture, aiOwnerProviderFixture, aiPresetFixture } from '@/test/aiFixtures'
import { API } from '@/test/fixtures'
import { Shell } from '@/components/Shell'
import { pageRoutes } from '@/routes'
import { renderApp, renderRouted } from '@/test/render'
import { server } from '@/test/server'
import { ProviderPage } from './ProviderPage'
import type { AiModelList, AiOwnerProvider } from './queries'

const ID = 'p-1'
const KEY = 'sk-new-key-999'

function Where() {
  return <p data-testid="where">{useLocation().pathname}</p>
}

/** Lands on the provider the way the add page does, with its first test in the router state. */
function Seed({ test }: { test: unknown }) {
  const navigate = useNavigate()
  useEffect(() => {
    void navigate(`/ai/${ID}`, { state: { test } })
  }, [navigate, test])
  return null
}

function app(test?: unknown) {
  return (
    <Routes>
      <Route path="/" element={<Seed test={test} />} />
      <Route path="/ai" element={<Where />} />
      <Route path="/ai/:id" element={<ProviderPage />} />
    </Routes>
  )
}

function mock(
  provider: Partial<AiOwnerProvider> = {},
  over: { models?: AiModelList; missing?: boolean; testBody?: object; testStatus?: number } = {},
) {
  const calls = { patch: vi.fn(), del: vi.fn(), test: vi.fn(), models: vi.fn() }
  let current = aiOwnerProviderFixture({ id: ID, ...provider })
  server.use(
    http.get(`${API}/api/v1/ai/presets`, () =>
      HttpResponse.json([aiPresetFixture({ key: 'hosted-one', name: 'Hosted One' })]),
    ),
    http.get(`${API}/api/v1/ai/providers/${ID}`, () =>
      over.missing ? HttpResponse.json({ code: 'not_found' }, { status: 404 }) : HttpResponse.json(current),
    ),
    http.patch(`${API}/api/v1/ai/providers/${ID}`, async ({ request }) => {
      const body = (await request.json()) as Record<string, unknown>
      calls.patch(body)
      current = {
        ...current,
        ...(typeof body.name === 'string' ? { name: body.name } : {}),
        ...(typeof body.base_url === 'string' ? { base_url: body.base_url } : {}),
        ...(body.make_default ? { is_default: true } : {}),
        ...('default_model' in body ? { default_model: body.default_model as string | null } : {}),
        ...(typeof body.api_key === 'string' ? { has_key: true } : {}),
      }
      return HttpResponse.json(current)
    }),
    http.delete(`${API}/api/v1/ai/providers/${ID}`, () => {
      calls.del()
      return new HttpResponse(null, { status: 204 })
    }),
    http.post(`${API}/api/v1/ai/providers/${ID}/test`, () => {
      calls.test()
      return HttpResponse.json(over.testBody ?? { ok: true, models_found: 3 }, { status: over.testStatus ?? 200 })
    }),
    http.get(`${API}/api/v1/ai/providers/${ID}/models`, () => {
      calls.models()
      return HttpResponse.json(over.models ?? { models: [aiModelFixture({ id: 'live-1', source: 'remote' })] })
    }),
  )
  return calls
}

describe('ProviderPage', () => {
  it('shows the provider without any key', async () => {
    mock({ name: 'My Alpha', base_url: 'https://api.alpha.test/v1', header_names: ['X-Org'], has_key: true })
    renderApp(app(), { route: `/ai/${ID}` })
    expect(await screen.findByRole('heading', { name: 'My Alpha' })).toBeInTheDocument()
    expect(await screen.findByText('Hosted One')).toBeInTheDocument()
    expect(screen.getByText('https://api.alpha.test/v1')).toBeInTheDocument()
    expect(screen.getByText('X-Org')).toBeInTheDocument()
    expect(screen.getByText('Stored, never shown')).toBeInTheDocument()
  })

  it('custom provider shows its display name', async () => {
    mock({ preset: 'custom' })
    renderApp(app(), { route: `/ai/${ID}` })
    expect(await screen.findByText('Custom provider')).toBeInTheDocument()
  })

  it('shows the first test the add page ran, without running another', async () => {
    const calls = mock()
    renderApp(app({ ok: true, models_found: 3 }), { route: '/' })
    expect(await screen.findByText('The provider answered and lists 3 models.')).toBeInTheDocument()
    expect(calls.test).not.toHaveBeenCalled()
    expect(calls.models).not.toHaveBeenCalled()
  })

  it('does not test or list models by itself', async () => {
    const calls = mock()
    renderApp(app(), { route: `/ai/${ID}` })
    await screen.findByRole('heading', { name: 'Hosted One' })
    expect(calls.test).not.toHaveBeenCalled()
    expect(calls.models).not.toHaveBeenCalled()
  })

  it('test ok without a model count', async () => {
    mock({}, { testBody: { ok: true } })
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    await user.click(await screen.findByRole('button', { name: 'Test connection' }))
    expect(await screen.findByText('The provider answered.')).toBeInTheDocument()
  })

  it('test failure shows the reason sentence', async () => {
    mock({}, { testBody: { ok: false, reason: 'key_rejected' } })
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    await user.click(await screen.findByRole('button', { name: 'Test connection' }))
    expect(
      await screen.findByText('The provider refused the key. Check that it is copied whole and still active.'),
    ).toBeInTheDocument()
  })

  it('a refused test adds the provider message under the reason', async () => {
    mock({}, { testBody: { ok: false, reason: 'bad_request', provider_message: 'Your credit balance is too low.' } })
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    await user.click(await screen.findByRole('button', { name: 'Test connection' }))
    expect(
      await screen.findByText('The provider could not accept this request. Try another model, or shorten the prompt.'),
    ).toBeInTheDocument()
    expect(screen.getByText('The provider said:', { exact: false })).toHaveTextContent(
      'The provider said: Your credit balance is too low.',
    )
  })

  it('a rate-limited test names the wait', async () => {
    mock({}, { testBody: { code: 'rate_limited' }, testStatus: 429 })
    server.use(
      http.post(`${API}/api/v1/ai/providers/${ID}/test`, () =>
        HttpResponse.json({ code: 'rate_limited' }, { status: 429, headers: { 'Retry-After': '20' } }),
      ),
    )
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    await user.click(await screen.findByRole('button', { name: 'Test connection' }))
    expect(await screen.findByRole('alert')).toHaveTextContent('20 seconds')
  })

  it('make default', async () => {
    const calls = mock({ is_default: false })
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    await user.click(await screen.findByRole('button', { name: 'Make default' }))
    await waitFor(() => {
      expect(calls.patch).toHaveBeenCalledWith({ make_default: true })
    })
    await waitFor(() => {
      expect(screen.queryByRole('button', { name: 'Make default' })).toBeNull()
    })
    expect(screen.getByText('Default')).toBeInTheDocument()
  })

  it('rename sends only the name', async () => {
    const calls = mock({ name: 'Old' })
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    const input = await screen.findByLabelText('Name')
    await user.clear(input)
    await user.type(input, 'New name')
    await user.click(screen.getByRole('button', { name: 'Rename' }))
    await waitFor(() => {
      expect(calls.patch).toHaveBeenCalledWith({ name: 'New name' })
    })
  })

  it('replace key sends only the key and clears the field', async () => {
    const calls = mock()
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    const input = await screen.findByLabelText('Replace the key')
    expect(input).toHaveValue('')
    expect(input).toHaveAttribute('type', 'password')
    await user.click(input)
    await user.paste(` ${KEY}\n`)
    await user.click(screen.getByRole('button', { name: 'Replace key' }))
    await waitFor(() => {
      expect(calls.patch).toHaveBeenCalledWith({ api_key: KEY })
    })
    expect(await screen.findByText('The key was replaced.')).toBeInTheDocument()
    expect(screen.getByLabelText('Replace the key')).toHaveValue('')
    expect(document.body.innerHTML).not.toContain(KEY)
  })

  it('an other model can be chosen as the default with the warning', async () => {
    const calls = mock({
      models: [aiModelFixture({ id: 'writer-1' }), aiModelFixture({ id: 'embed-1', kind: 'other' })],
      default_model: 'writer-1',
    })
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    await user.click(await screen.findByRole('combobox', { name: 'Default model' }))
    const options = screen.getAllByRole('option').map((o) => o.textContent)
    expect(options).toEqual([
      'No default model',
      'writer-1',
      'embed-1 (Probably not for writing posts)',
      'Another model…',
    ])
    await user.click(screen.getByRole('option', { name: /embed-1/ }))
    await waitFor(() => {
      expect(calls.patch).toHaveBeenCalledWith({ default_model: 'embed-1' })
    })
    expect(await screen.findByText('This model may not write text; generation may fail.')).toBeInTheDocument()
  })

  it('a model missing from the list can be typed as the default', async () => {
    const calls = mock({ models: [aiModelFixture({ id: 'writer-1' })], default_model: 'writer-1' })
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    await user.click(await screen.findByRole('combobox', { name: 'Default model' }))
    await user.click(screen.getByRole('option', { name: 'Another model…' }))
    await user.type(screen.getByLabelText('Model ID'), ' llama3.2 ')
    await user.click(screen.getByRole('button', { name: 'Save model' }))
    await waitFor(() => {
      expect(calls.patch).toHaveBeenCalledWith({ default_model: 'llama3.2' })
    })
  })

  it('the default model can be cleared', async () => {
    const calls = mock({ models: [aiModelFixture({ id: 'writer-1' })], default_model: 'writer-1' })
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    const select = await screen.findByRole('combobox', { name: 'Default model' })
    expect(select).toHaveTextContent('writer-1')
    await user.click(select)
    await user.click(screen.getByRole('option', { name: 'No default model' }))
    await waitFor(() => {
      expect(calls.patch).toHaveBeenCalledWith({ default_model: null })
    })
    await waitFor(() => {
      expect(screen.getByRole('combobox', { name: 'Default model' })).toHaveTextContent('No default model')
    })
    expect(screen.getByText('Used when a request does not name a model.')).toBeInTheDocument()
  })

  it('with no known models, the default model is typed instead of picked', async () => {
    const calls = mock({ models: [], default_model: null })
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    const input = await screen.findByLabelText('Model ID')
    expect(screen.queryByRole('combobox', { name: 'Default model' })).toBeNull()
    expect(screen.getByRole('button', { name: 'Save model' })).toBeDisabled()
    await user.type(input, 'qwen3')
    await user.click(screen.getByRole('button', { name: 'Save model' }))
    await waitFor(() => {
      expect(calls.patch).toHaveBeenCalledWith({ default_model: 'qwen3' })
    })
  })

  it('changes the address and tests the new one', async () => {
    const calls = mock({ base_url: 'http://localhost:11434/v1' }, { testBody: { ok: false, reason: 'unavailable' } })
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    await user.click(await screen.findByRole('button', { name: 'Test connection' }))
    expect(
      await screen.findByText('The provider is not available right now. Try again in a few minutes.'),
    ).toBeInTheDocument()
    server.use(
      http.post(`${API}/api/v1/ai/providers/${ID}/test`, () => HttpResponse.json({ ok: true, models_found: 2 })),
    )
    const input = screen.getByLabelText('Address')
    expect(input).toHaveValue('http://localhost:11434/v1')
    await user.clear(input)
    await user.type(input, 'http://host.docker.internal:11434/v1')
    await user.click(screen.getByRole('button', { name: 'Save address' }))
    await waitFor(() => {
      expect(calls.patch).toHaveBeenCalledWith({ base_url: 'http://host.docker.internal:11434/v1' })
    })
    expect(await screen.findByText('The provider answered and lists 2 models.')).toBeInTheDocument()
    expect(screen.queryByText(/not available right now/)).toBeNull()
  })

  it('a refused address says why', async () => {
    mock({ base_url: 'http://localhost:11434/v1' })
    server.use(
      http.patch(`${API}/api/v1/ai/providers/${ID}`, () =>
        HttpResponse.json(
          {
            code: 'validation_failed',
            violations: [
              {
                code: 'agent_rule',
                path: 'base_url',
                params: {
                  message: {
                    key: 'ai.private_endpoint_refused',
                    en: 'Local and private addresses need ai.allow_private_endpoints turned on by the administrator.',
                  },
                },
              },
            ],
          },
          { status: 422 },
        ),
      ),
    )
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    const input = await screen.findByLabelText('Address')
    await user.clear(input)
    await user.type(input, 'http://10.0.0.5/v1')
    await user.click(screen.getByRole('button', { name: 'Save address' }))
    const alert = await screen.findByRole('alert')
    expect(alert).toHaveTextContent('The change was not saved:')
    expect(alert).toHaveTextContent('Local and private addresses need ai.allow_private_endpoints turned on')
  })

  it('a local preset explains what localhost means inside Docker', async () => {
    const calls = mock({ preset: 'ollama', base_url: 'http://localhost:11434/v1' })
    server.use(
      http.get(`${API}/api/v1/ai/presets`, () =>
        HttpResponse.json([aiPresetFixture({ key: 'ollama', name: 'Ollama (local)', local: true })]),
      ),
    )
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    expect(await screen.findByText('http://host.docker.internal:11434/v1')).toBeInTheDocument()
    await user.click(screen.getByRole('button', { name: 'Use this address' }))
    await waitFor(() => {
      expect(calls.patch).toHaveBeenCalledWith({ base_url: 'http://host.docker.internal:11434/v1' })
    })
    expect(await screen.findByText('The provider answered and lists 3 models.')).toBeInTheDocument()
    expect(calls.test).toHaveBeenCalledTimes(1)
    expect(screen.getByLabelText('Address')).toHaveValue('http://host.docker.internal:11434/v1')
    // The new address is not on localhost, so the hint is gone.
    expect(screen.queryByRole('button', { name: 'Use this address' })).toBeNull()
  })

  it('a hosted preset has no Docker hint', async () => {
    mock()
    renderApp(app(), { route: `/ai/${ID}` })
    await screen.findByText('Hosted One')
    expect(screen.queryByText(/host\.docker\.internal/)).toBeNull()
  })

  it('loads the live model list only on request, and the select agrees with the list', async () => {
    const calls = mock(
      {},
      {
        models: {
          models: [
            aiModelFixture({ id: 'writer-1' }),
            aiModelFixture({ id: 'live-embed', kind: 'other', source: 'remote' }),
          ],
        },
      },
    )
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    await user.click(await screen.findByRole('button', { name: 'Show all models' }))
    const other = await screen.findByRole('list', { name: 'Probably not for writing posts' })
    expect(other).toHaveTextContent('live-embed')
    expect(calls.models).toHaveBeenCalledTimes(1)
    await user.click(screen.getByRole('combobox', { name: 'Default model' }))
    expect(screen.getAllByRole('option').map((o) => o.textContent)).toContain(
      'live-embed (Probably not for writing posts)',
    )
  })

  it('delete asks first', async () => {
    const calls = mock({ name: 'Doomed' })
    const user = userEvent.setup()
    renderApp(app(), { route: `/ai/${ID}` })
    await user.click(await screen.findByRole('button', { name: 'Delete' }))
    expect(calls.del).not.toHaveBeenCalled()
    const dialog = await screen.findByRole('alertdialog')
    expect(within(dialog).getByText('Delete this provider?')).toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Cancel' }))
    expect(calls.del).not.toHaveBeenCalled()
    await user.click(screen.getByRole('button', { name: 'Delete' }))
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: /^Delete .*Doomed/ }))
    await waitFor(() => {
      expect(calls.del).toHaveBeenCalledTimes(1)
    })
    expect(await screen.findByTestId('where')).toHaveTextContent('/ai')
  })

  it('says so when the provider is gone', async () => {
    mock({}, { missing: true })
    renderApp(app(), { route: `/ai/${ID}` })
    expect(await screen.findByText('This provider does not exist.')).toBeInTheDocument()
  })

  it('renders right-to-left with the user-written name kept as typed', async () => {
    document.documentElement.dir = 'rtl'
    mock({ name: 'مزود' })
    renderApp(app(), { route: `/ai/${ID}` })
    const heading = await screen.findByRole('heading', { name: 'مزود' })
    expect(heading.querySelector('bdi')).toHaveAttribute('dir', 'auto')
    document.documentElement.dir = 'ltr'
  })
})

describe('ProviderPage breadcrumb trail', () => {
  const inShell = (route: string) => renderRouted([{ element: <Shell />, children: pageRoutes }], { route })
  const trail = () => screen.findByRole('navigation', { name: 'Breadcrumb' })

  it('names the provider from the page read, with no request of its own', async () => {
    mock({ name: 'My Alpha' })
    const reads = vi.fn()
    server.events.on('request:start', ({ request }) => {
      if (request.method === 'GET' && new URL(request.url).pathname === `/api/v1/ai/providers/${ID}`) reads()
    })
    inShell(`/ai/${ID}`)
    await screen.findByRole('heading', { name: 'My Alpha' })
    const nav = await trail()
    expect(within(nav).getByRole('link', { name: 'AI providers' })).toHaveAttribute('href', '/ai')
    await waitFor(() => {
      expect(within(nav).getByText('My Alpha').parentElement).toHaveAttribute('aria-current', 'page')
    })
    expect(reads).toHaveBeenCalledTimes(1)
    server.events.removeAllListeners()
  })

  it('stops at AI providers when the provider is gone', async () => {
    mock({}, { missing: true })
    inShell(`/ai/${ID}`)
    expect(await screen.findByText('This provider does not exist.')).toBeInTheDocument()
    const nav = await trail()
    await waitFor(() => {
      expect(within(nav).getAllByRole('listitem')).toHaveLength(1)
    })
  })
})
