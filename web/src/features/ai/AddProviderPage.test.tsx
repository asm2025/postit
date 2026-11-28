import { useQueryClient } from '@tanstack/react-query'
import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { StrictMode, useEffect } from 'react'
import { Link, Route, Routes, useLocation } from 'react-router'
import { vi } from 'vitest'
import { aiOwnerProviderFixture, aiPresetFixture } from '@/test/aiFixtures'
import { API } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { AddProviderPage } from './AddProviderPage'

const KEY = 'sk-secret-123'

const presets = [
  aiPresetFixture({ key: 'host-a', name: 'Alpha AI', subscription_note: true }),
  aiPresetFixture({ key: 'local-a', name: 'Llama Local', local: true, base_url: 'http://localhost:8080/v1' }),
  aiPresetFixture({ key: 'host-b', name: 'Beta AI' }),
  aiPresetFixture({ key: 'local-off', name: 'Hidden Local', local: true, available: false }),
]

function Landing() {
  const location = useLocation()
  return <p data-testid="landing">{`${location.pathname} ${JSON.stringify(location.state)}`}</p>
}

let dump: () => string = () => ''
function Probe() {
  const qc = useQueryClient()
  useEffect(() => {
    dump = () =>
      JSON.stringify([
        qc
          .getQueryCache()
          .findAll()
          .map((q) => q.state.data),
        qc
          .getMutationCache()
          .getAll()
          .map((m) => [m.state.variables, m.state.data]),
      ])
  })
  return null
}

function app() {
  return (
    <StrictMode>
      <Probe />
      <Routes>
        <Route path="/ai/new" element={<AddProviderPage />} />
        <Route path="/ai/:id" element={<Landing />} />
      </Routes>
    </StrictMode>
  )
}

function mock(create?: () => Response | Promise<Response>) {
  const calls = { create: vi.fn(), test: vi.fn() }
  server.use(
    http.get(`${API}/api/v1/ai/presets`, () => HttpResponse.json(presets)),
    http.post(`${API}/api/v1/ai/providers`, async ({ request }) => {
      calls.create(await request.json())
      return create ? create() : HttpResponse.json(aiOwnerProviderFixture({ id: 'new-1' }), { status: 201 })
    }),
    http.post(`${API}/api/v1/ai/providers/new-1/test`, () => {
      calls.test()
      return HttpResponse.json({ ok: true, models_found: 3 })
    }),
  )
  return calls
}

const validation = (body: object) => () => HttpResponse.json({ code: 'validation_failed', ...body }, { status: 422 })

async function openPreset(name: string) {
  await userEvent.setup().click(await screen.findByRole('button', { name: `Choose ${name}` }))
}

describe('AddProviderPage', () => {
  it('presets list hosted first and local only when available', async () => {
    mock()
    renderApp(app(), { route: '/ai/new' })
    await screen.findByRole('button', { name: 'Choose Alpha AI' })
    const names = screen.getAllByRole('button', { name: /^Choose / }).map((b) => b.textContent)
    expect(names.map((n) => n.replace('Choose ', ''))).toEqual([
      'Alpha AI',
      'Beta AI',
      'Llama Local',
      'Custom provider',
    ])
    expect(screen.queryByText('Hidden Local')).toBeNull()
    expect(screen.getByText('Runs on your own machine')).toBeInTheDocument()
  })

  it('subscription note shows', async () => {
    mock()
    renderApp(app(), { route: '/ai/new' })
    await screen.findByRole('button', { name: 'Choose Alpha AI' })
    expect(screen.getAllByText('Needs a paid plan with this provider; a free account may not work.')).toHaveLength(1)
    const guide = screen.getAllByRole('link', { name: 'Get your key' })[0]
    expect(guide).toHaveAttribute('href', 'https://example.test/keys')
    expect(guide).toHaveAttribute('target', '_blank')
    expect(guide).toHaveAttribute('rel', 'noopener noreferrer')
  })

  it('key is trimmed, masked, and never prefilled', async () => {
    const calls = mock()
    const user = userEvent.setup()
    renderApp(app(), { route: '/ai/new' })
    await openPreset('Alpha AI')
    const input = await screen.findByLabelText('API key')
    expect(input).toHaveAttribute('type', 'password')
    expect(input).toHaveValue('')
    await user.click(input)
    await user.paste(` ${KEY}\n `)
    await user.click(screen.getByRole('button', { name: 'Add provider' }))
    await waitFor(() => {
      expect(calls.create).toHaveBeenCalledWith({ preset: 'host-a', api_key: KEY })
    })
  })

  it('a local preset does not need a key', async () => {
    const calls = mock()
    const user = userEvent.setup()
    renderApp(app(), { route: '/ai/new' })
    await openPreset('Llama Local')
    expect(await screen.findByLabelText('API key (optional for a local server)')).not.toBeRequired()
    await user.click(screen.getByRole('button', { name: 'Add provider' }))
    await waitFor(() => {
      expect(calls.create).toHaveBeenCalledWith({ preset: 'local-a' })
    })
  })

  it('sends the default model when one is typed', async () => {
    const calls = mock()
    const user = userEvent.setup()
    renderApp(app(), { route: '/ai/new' })
    await openPreset('Beta AI')
    await user.type(await screen.findByLabelText('Default model (optional)'), ' model-x ')
    await user.click(screen.getByLabelText('API key'))
    await user.paste(KEY)
    await user.click(screen.getByRole('button', { name: 'Add provider' }))
    await waitFor(() => {
      expect(calls.create).toHaveBeenCalledWith({ preset: 'host-b', api_key: KEY, default_model: 'model-x' })
    })
  })

  it('create runs exactly one test and shows the result', async () => {
    const calls = mock()
    const user = userEvent.setup()
    renderApp(app(), { route: '/ai/new' })
    await openPreset('Alpha AI')
    await user.click(await screen.findByLabelText('API key'))
    await user.paste(KEY)
    await user.click(screen.getByRole('button', { name: 'Add provider' }))
    const landing = await screen.findByTestId('landing')
    expect(landing).toHaveTextContent('/ai/new-1')
    expect(landing).toHaveTextContent('"ok":true')
    expect(landing).toHaveTextContent('"models_found":3')
    expect(calls.create).toHaveBeenCalledTimes(1)
    expect(calls.test).toHaveBeenCalledTimes(1)
  })

  it('still lands on the provider when the test itself fails', async () => {
    mock()
    server.use(
      http.post(`${API}/api/v1/ai/providers/new-1/test`, () =>
        HttpResponse.json({ code: 'rate_limited' }, { status: 429 }),
      ),
    )
    const user = userEvent.setup()
    renderApp(app(), { route: '/ai/new' })
    await openPreset('Alpha AI')
    await user.click(await screen.findByLabelText('API key'))
    await user.paste(KEY)
    await user.click(screen.getByRole('button', { name: 'Add provider' }))
    expect(await screen.findByTestId('landing')).toHaveTextContent('/ai/new-1 {"test":null}')
  })

  it('someone who leaves while the first test runs stays where they went', async () => {
    mock()
    const gate = { open: null as (() => void) | null }
    server.use(
      http.post(
        `${API}/api/v1/ai/providers/new-1/test`,
        () =>
          new Promise<Response>((resolve) => {
            gate.open = () => {
              resolve(HttpResponse.json({ ok: true, models_found: 1 }))
            }
          }),
      ),
    )
    const user = userEvent.setup()
    renderApp(
      <Routes>
        <Route
          path="/ai/new"
          element={
            <>
              <AddProviderPage />
              <Link to="/elsewhere">leave</Link>
            </>
          }
        />
        <Route path="/ai/:id" element={<Landing />} />
        <Route path="/elsewhere" element={<p>elsewhere</p>} />
      </Routes>,
      { route: '/ai/new' },
    )
    await openPreset('Alpha AI')
    await user.click(await screen.findByLabelText('API key'))
    await user.paste(KEY)
    await user.click(screen.getByRole('button', { name: 'Add provider' }))
    await waitFor(() => {
      expect(gate.open).not.toBeNull()
    })
    await user.click(screen.getByRole('link', { name: 'leave' }))
    expect(await screen.findByText('elsewhere')).toBeInTheDocument()
    gate.open?.()
    await new Promise((r) => setTimeout(r, 50))
    expect(screen.getByText('elsewhere')).toBeInTheDocument()
    expect(screen.queryByTestId('landing')).toBeNull()
  })

  it('custom entry that is not JSON is caught before sending', async () => {
    const calls = mock()
    const user = userEvent.setup()
    renderApp(app(), { route: '/ai/new' })
    await openPreset('Custom provider')
    await user.click(await screen.findByLabelText('Provider entry'))
    await user.paste('provider: nope')
    await user.click(screen.getByRole('button', { name: 'Add custom provider' }))
    expect(await screen.findByText('This is not valid JSON. Check the braces and quotes.')).toBeInTheDocument()
    expect(calls.create).not.toHaveBeenCalled()
  })

  it('a custom entry is sent as parsed JSON', async () => {
    const calls = mock()
    const user = userEvent.setup()
    renderApp(app(), { route: '/ai/new' })
    await openPreset('Custom provider')
    await user.click(await screen.findByLabelText('Provider entry'))
    await user.paste('{"provider":{"mine":{"name":"Mine"}}}')
    await user.click(screen.getByRole('button', { name: 'Add custom provider' }))
    await waitFor(() => {
      expect(calls.create).toHaveBeenCalledWith({ opencode: { provider: { mine: { name: 'Mine' } } } })
    })
  })

  it('server violations show at their paths on the custom entry', async () => {
    mock(
      validation({
        violations: [
          {
            code: 'agent_rule',
            path: 'provider.mine.options.apiKey',
            params: { message: { key: 'ai.substitution_unsupported', en: 'Values like {env:KEY} are not supported.' } },
          },
          {
            code: 'agent_rule',
            path: 'provider.mine.options.baseURL',
            params: { message: { key: 'ai.base_url_https_required', en: 'The address must start with https://.' } },
          },
        ],
      }),
    )
    const user = userEvent.setup()
    renderApp(app(), { route: '/ai/new' })
    await openPreset('Custom provider')
    await user.click(await screen.findByLabelText('Provider entry'))
    await user.paste('{"provider":{"mine":{}}}')
    await user.click(screen.getByRole('button', { name: 'Add custom provider' }))
    const list = await screen.findByRole('alert')
    expect(within(list).getByText('provider.mine.options.apiKey')).toBeInTheDocument()
    expect(within(list).getByText('Values like {env:KEY} are not supported.')).toBeInTheDocument()
    expect(within(list).getByText('provider.mine.options.baseURL')).toBeInTheDocument()
    expect(within(list).getByText('The address must start with https://.')).toBeInTheDocument()
    // The pasted text stays so it can be fixed.
    expect(screen.getByLabelText('Provider entry')).toHaveValue('{"provider":{"mine":{}}}')
  })

  it('server violations show on the preset form', async () => {
    mock(
      validation({
        violations: [
          {
            code: 'agent_rule',
            path: 'api_key',
            params: { message: { key: 'ai.api_key_required', en: 'This provider needs a key.' } },
          },
        ],
      }),
    )
    const user = userEvent.setup()
    renderApp(app(), { route: '/ai/new' })
    await openPreset('Alpha AI')
    await user.click(await screen.findByLabelText('API key'))
    await user.paste(KEY)
    await user.click(screen.getByRole('button', { name: 'Add provider' }))
    const list = await screen.findByRole('alert')
    expect(within(list).getByText('api_key')).toBeInTheDocument()
    expect(within(list).getByText('This provider needs a key.')).toBeInTheDocument()
    // The typed key is still there to correct; it is cleared only on success.
    expect(screen.getByLabelText('API key')).toHaveValue(KEY)
  })

  it('field preset shows when both are sent', async () => {
    mock(validation({ field: 'preset' }))
    const user = userEvent.setup()
    renderApp(app(), { route: '/ai/new' })
    await openPreset('Alpha AI')
    await user.click(await screen.findByLabelText('API key'))
    await user.paste(KEY)
    await user.click(screen.getByRole('button', { name: 'Add provider' }))
    expect(await screen.findByText('Choose a preset or paste an entry, not both.')).toBeInTheDocument()
  })

  it('the key never reaches storage or the caches', async () => {
    const stored: string[] = []
    const spy = vi.spyOn(Storage.prototype, 'setItem').mockImplementation((k, v) => {
      stored.push(`${k}=${v}`)
    })
    mock()
    const user = userEvent.setup()
    renderApp(app(), { route: '/ai/new' })
    await openPreset('Alpha AI')
    await user.click(await screen.findByLabelText('API key'))
    await user.paste(KEY)
    await user.click(screen.getByRole('button', { name: 'Add provider' }))
    await screen.findByTestId('landing')
    spy.mockRestore()
    expect(stored.join('\n')).not.toContain(KEY)
    await waitFor(() => {
      expect(dump()).not.toContain(KEY)
    })
    expect(window.location.href).not.toContain(KEY)
  })

  it('clears the key from the form once the provider is added', async () => {
    mock()
    const user = userEvent.setup()
    renderApp(app(), { route: '/ai/new' })
    await openPreset('Alpha AI')
    await user.click(await screen.findByLabelText('API key'))
    await user.paste(KEY)
    await user.click(screen.getByRole('button', { name: 'Add provider' }))
    await screen.findByTestId('landing')
    expect(document.body.innerHTML).not.toContain(KEY)
  })

  describe('while the first test runs after the provider was added', () => {
    function slowTest() {
      let release: () => void = () => undefined
      const gate = new Promise<void>((resolve) => {
        release = resolve
      })
      server.use(
        http.post(`${API}/api/v1/ai/providers/new-1/test`, async () => {
          await gate
          return HttpResponse.json({ ok: true })
        }),
      )
      return release
    }

    it('the typed key is already gone from the form, the DOM, and the caches', async () => {
      const calls = mock()
      const release = slowTest()
      const user = userEvent.setup()
      renderApp(app(), { route: '/ai/new' })
      await openPreset('Alpha AI')
      await user.click(await screen.findByLabelText('API key'))
      await user.paste(KEY)
      await user.click(screen.getByRole('button', { name: 'Add provider' }))
      await waitFor(() => {
        expect(calls.create).toHaveBeenCalledTimes(1)
      })
      await waitFor(() => {
        expect(screen.getByLabelText('API key')).toHaveValue('')
      })
      expect(document.body.innerHTML).not.toContain(KEY)
      await waitFor(() => {
        expect(dump()).not.toContain(KEY)
      })
      expect(screen.queryByTestId('landing')).toBeNull() // the test is still running
      release()
      await screen.findByTestId('landing')
    })

    it('a key inside a pasted entry is gone too', async () => {
      const calls = mock()
      const release = slowTest()
      const user = userEvent.setup()
      renderApp(app(), { route: '/ai/new' })
      await openPreset('Custom provider')
      const entry = `{"provider":{"mine":{"options":{"apiKey":"${KEY}"}}}}`
      await user.click(await screen.findByLabelText('Provider entry'))
      await user.paste(entry)
      await user.click(screen.getByRole('button', { name: 'Add custom provider' }))
      await waitFor(() => {
        expect(calls.create).toHaveBeenCalledTimes(1)
      })
      await waitFor(() => {
        expect(screen.getByLabelText('Provider entry')).toHaveValue('')
      })
      expect(document.body.innerHTML).not.toContain(KEY)
      await waitFor(() => {
        expect(dump()).not.toContain(KEY)
      })
      release()
      await screen.findByTestId('landing')
    })
  })

  describe.each(['ltr', 'rtl'] as const)('in %s', (dir) => {
    beforeEach(() => {
      document.documentElement.dir = dir
    })
    afterEach(() => {
      document.documentElement.dir = 'ltr'
    })

    it('renders the choices and keeps the key left-to-right', async () => {
      mock()
      const user = userEvent.setup()
      renderApp(app(), { route: '/ai/new' })
      await openPreset('Alpha AI')
      expect(await screen.findByLabelText('API key')).toHaveAttribute('dir', 'ltr')
      await user.click(screen.getByRole('button', { name: 'Choose another provider' }))
      expect(await screen.findByRole('button', { name: 'Choose Beta AI' })).toBeInTheDocument()
    })
  })
})
