import { cleanup, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { Outlet, useLocation } from 'react-router'
import { ConnectPage } from '@/features/accounts/connect/ConnectPage'
import { OAuthDonePage } from '@/features/accounts/connect/OAuthDonePage'
import { AddProviderPage } from '@/features/ai/AddProviderPage'
import { HomePage } from '@/features/home/HomePage'
import { useMe } from '@/features/me/useMe'
import { usePreferences } from '@/features/me/usePreferences'
import { aiOwnerProviderFixture, aiPresetFixture } from '@/test/aiFixtures'
import {
  accountFixture,
  API,
  delegatedWorkspaceFixture,
  meFixture,
  ownWorkspaceFixture,
  platformFixture,
  preferencesFixture,
  type Preferences,
} from '@/test/fixtures'
import { renderRouted } from '@/test/render'
import { server } from '@/test/server'
import { SetupWizard } from './SetupWizard'
import { setReturnPath } from './returnPath'
import { useSetupData } from './useSetupData'
import { useSetupRedirect } from './useSetupRedirect'

const OWNER = '00000000-0000-7000-8000-0000000000aa'
const FUTURE = '2999-01-01T00:10:00Z'

const credentials = platformFixture('p1', 'Pixelfed', {
  connect: {
    method: 'credentials',
    schema: {
      type: 'object',
      properties: { host: { type: 'string', 'x-postit-label': { key: 'p1.host', en: 'Server' } } },
      required: ['host'],
      additionalProperties: false,
    } as never,
  },
})

interface Setup {
  prefs?: Partial<Preferences>
  brand?: boolean
  accounts?: number
  providers?: number
  ai?: boolean
  me?: Partial<ReturnType<typeof meFixture>>
}

function mock(opts: Setup = {}) {
  let prefs = preferencesFixture({ setup_completed_at: null, timezone: null, ...opts.prefs })
  let brandId: string | null = opts.brand ? 'brand-1' : null
  let accounts = opts.accounts ?? 0
  const calls = { prefs: [] as Record<string, unknown>[], brand: [] as Record<string, unknown>[] }
  const brandBody = () => ({
    id: brandId,
    description: '',
    audience: '',
    offerings: '',
    avoid_words: [],
    examples: [],
    default_language: null,
  })
  server.use(
    http.get(`${API}/api/v1/me`, () => HttpResponse.json(meFixture(opts.me))),
    http.get(`${API}/api/v1/me/preferences`, () => HttpResponse.json(prefs)),
    http.put(`${API}/api/v1/me/preferences`, async ({ request }) => {
      const body = (await request.json()) as Record<string, unknown>
      calls.prefs.push(body)
      if (body.timezone) prefs = { ...prefs, timezone: body.timezone as string }
      if (body.setup_completed) prefs = { ...prefs, setup_completed_at: '2026-12-09T10:00:00Z' }
      if (typeof body.checklist_dismissed === 'boolean')
        prefs = { ...prefs, checklist_dismissed: body.checklist_dismissed }
      return HttpResponse.json(prefs)
    }),
    http.get(`${API}/api/v1/brand-profile`, () => HttpResponse.json(brandBody())),
    http.put(`${API}/api/v1/brand-profile`, async ({ request }) => {
      calls.brand.push((await request.json()) as Record<string, unknown>)
      brandId = 'brand-1'
      return HttpResponse.json({ ...brandBody(), ...calls.brand[calls.brand.length - 1] })
    }),
    http.get(`${API}/api/v1/accounts`, () =>
      HttpResponse.json({
        data: Array.from({ length: accounts }, (_, i) => accountFixture({ id: `a${String(i)}` })),
        page: 1,
        page_size: 1,
        total: accounts,
      }),
    ),
    http.get(`${API}/api/v1/platforms`, () => HttpResponse.json([credentials])),
    http.get(`${API}/api/v1/platforms/:id/icon`, () => new Promise(() => undefined)),
    http.post(`${API}/api/v1/accounts/credentials/p1`, () => {
      return HttpResponse.json({
        connect_id: 'cid-1',
        pending_id: 'pend-1',
        expires_at: FUTURE,
        discovered: [{ remote_id: 'r1', display_name: 'Shop', handle: '@shop' }],
      })
    }),
    http.post(`${API}/api/v1/accounts/connect/:cid/confirm`, () => {
      accounts += 1
      return HttpResponse.json({ connected: [{ id: 'a1' }], skipped_elsewhere: 0, unknown: [] })
    }),
    http.delete(`${API}/api/v1/accounts/pending-connections/:id`, () => new HttpResponse(null, { status: 204 })),
    http.get(`${API}/api/v1/accounts/connect/cid-9`, () =>
      HttpResponse.json({
        connect: 'oauth',
        discovered: [{ remote_id: 'r1', display_name: 'Chirp shop', handle: '@chirp' }],
        expires_at: FUTURE,
        pending_id: 'pend-9',
        platform: 'p2',
      }),
    ),
  )
  if (opts.ai !== false && (opts.ai || opts.providers !== undefined)) {
    server.use(
      http.get(`${API}/api/v1/ai/presets`, () => HttpResponse.json([aiPresetFixture()])),
      http.get(`${API}/api/v1/ai/providers`, () =>
        HttpResponse.json(Array.from({ length: opts.providers ?? 0 }, () => aiOwnerProviderFixture())),
      ),
    )
  }
  return calls
}

function Where({ label }: { label: string }) {
  const { pathname } = useLocation()
  return (
    <p data-testid="where">
      {label} {pathname}
    </p>
  )
}

function Host() {
  useSetupRedirect()
  const me = useMe()
  const prefs = usePreferences()
  return (
    <>
      {/* Shown once the redirect has read what it decides on: a test that expects no move waits on this. */}
      <p data-testid="redirect-read">{me.data && prefs.data ? 'read' : ''}</p>
      <Outlet />
    </>
  )
}

/** Waits until the redirect has decided: after this, a move it was going to make has happened. */
async function redirectRead() {
  await waitFor(() => {
    expect(screen.getByTestId('redirect-read')).toHaveTextContent('read')
  })
}

function SetupProbe() {
  return <p data-testid="setup-data">{useSetupData().status}</p>
}

const routes = [
  {
    element: <Host />,
    children: [
      { path: '/', element: <Where label="home" /> },
      { path: '/queue', element: <Where label="queue" /> },
      { path: '/setup', element: <SetupWizard /> },
      { path: '/accounts', element: <Where label="accounts" /> },
      { path: '/accounts/connect', element: <ConnectPage /> },
      { path: '/accounts/connect/:platform', element: <ConnectPage /> },
      { path: '/oauth-done', element: <OAuthDonePage /> },
      { path: '/ai/new', element: <Where label="add-provider" /> },
    ],
  },
]

const wizardTitle = () => screen.findByRole('heading', { name: 'Set up postit' }, { timeout: 3000 })
const stepTitle = (name: string) => screen.findByRole('heading', { level: 2, name })

afterEach(() => {
  // Unmount first: a live page could write the session flag again after it is cleared.
  cleanup()
  sessionStorage.clear()
  document.documentElement.dir = 'ltr'
})

describe('the redirect', () => {
  it('wizard opens on first visit and resumes at the first undone step', async () => {
    mock({ prefs: { timezone: 'Europe/Paris' }, brand: true })
    const { router } = renderRouted(routes, { route: '/' })
    await wizardTitle()
    expect(router.state.location.pathname).toBe('/setup')
    // Time zone and brand are done, so it opens on the account step.
    expect(await stepTitle('Connect an account')).toBeInTheDocument()
  })

  it('skip setup never reopens it', async () => {
    const calls = mock()
    const user = userEvent.setup()
    const { router, unmount } = renderRouted(routes, { route: '/' })
    await user.click(await screen.findByRole('button', { name: 'Skip setup' }))
    await waitFor(() => {
      expect(router.state.location.pathname).toBe('/')
    })
    expect(calls.prefs).toContainEqual({ setup_completed: true })
    unmount()
    sessionStorage.clear() // a new tab session
    const again = renderRouted(routes, { route: '/' })
    expect(await screen.findByTestId('where')).toHaveTextContent('home /')
    expect(again.router.state.location.pathname).toBe('/')
  })

  it('a reload on /setup stays in the wizard', async () => {
    mock()
    const { router } = renderRouted(routes, { route: '/setup' })
    await wizardTitle()
    expect(router.state.location.pathname).toBe('/setup')
  })

  it('leaving by a nav link is not redirected again in the same session', async () => {
    mock()
    const { router } = renderRouted(routes, { route: '/' })
    await wizardTitle()
    await router.navigate('/queue')
    expect(await screen.findByTestId('where')).toHaveTextContent('queue /queue')
    await router.navigate('/')
    expect(await screen.findByTestId('where')).toHaveTextContent('home /')
  })

  it('a new session redirects again', async () => {
    mock()
    const first = renderRouted(routes, { route: '/' })
    await wizardTitle()
    first.unmount()
    const same = renderRouted(routes, { route: '/' })
    expect(await screen.findByTestId('where')).toHaveTextContent('home /')
    same.unmount()
    sessionStorage.clear()
    const fresh = renderRouted(routes, { route: '/' })
    await wizardTitle()
    expect(fresh.router.state.location.pathname).toBe('/setup')
  })

  it('never fires from the connect, oauth-done, and add-provider pages', async () => {
    mock()
    for (const route of ['/accounts/connect', '/accounts/connect/p1', '/oauth-done?result=error&code=x', '/ai/new']) {
      const view = renderRouted(routes, { route })
      await redirectRead()
      expect(view.router.state.location.pathname).toBe(route.split('?')[0])
      expect(sessionStorage.getItem('postit.setupRedirected')).toBeNull()
      view.unmount()
    }
  })

  it('pending accounts are never redirected', async () => {
    mock({ me: { status: 'pending' } })
    const { router } = renderRouted(routes, { route: '/' })
    await redirectRead()
    expect(router.state.location.pathname).toBe('/')
  })

  it('delegated workspace never redirects or shows the checklist', async () => {
    mock()
    const view = renderRouted(
      [
        {
          element: <Host />,
          children: [
            { path: '/', element: <HomePage /> },
            { path: '/setup', element: <SetupWizard /> },
          ],
        },
      ],
      { route: '/', actAs: OWNER, workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER)] },
    )
    await screen.findByText('Your account')
    await redirectRead()
    expect(view.router.state.location.pathname).toBe('/')
    expect(screen.queryByRole('heading', { name: 'Finish setting up' })).toBeNull()
  })
})

describe('the wizard', () => {
  it('saves the confirmed time zone on Next and moves to the brand step', async () => {
    const calls = mock()
    const user = userEvent.setup()
    renderRouted(routes, { route: '/setup' })
    expect(await stepTitle('Time zone')).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Skip setup' })).toBeInTheDocument()
    await user.click(screen.getByRole('button', { name: 'Next' }))
    expect(await stepTitle('Describe your brand')).toBeInTheDocument()
    expect(calls.prefs).toHaveLength(1)
    expect(calls.prefs[0]).toHaveProperty('timezone')
  })

  it('no AI on the server drops the AI item and step', async () => {
    mock({ prefs: { timezone: 'Europe/Paris' }, brand: true })
    renderRouted(routes, { route: '/setup' })
    await stepTitle('Connect an account')
    // The account step is the last one, so it offers Finish.
    expect(screen.getByRole('button', { name: 'Finish' })).toBeInTheDocument()
    expect(screen.queryByRole('heading', { name: 'Add an AI key' })).toBeNull()
    expect(screen.getByText('Step 3 of 3')).toBeInTheDocument()
  })

  it('with AI on the server there is a fourth step', async () => {
    mock({ prefs: { timezone: 'Europe/Paris' }, brand: true, accounts: 1, providers: 0 })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/setup' })
    expect(await stepTitle('Add an AI key')).toBeInTheDocument()
    expect(screen.getByText('Step 4 of 4')).toBeInTheDocument()
    setReturnPath('/other') // ignored
    await user.click(screen.getByRole('button', { name: 'Add an AI key' }))
    expect(await screen.findByTestId('where')).toHaveTextContent('add-provider /ai/new')
    expect(sessionStorage.getItem('postit.returnPath')).toBe('/setup')
  })

  it('finishing sends setup_completed and goes home', async () => {
    const calls = mock({ prefs: { timezone: 'Europe/Paris' }, brand: true, accounts: 1 })
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/setup' })
    await user.click(await screen.findByRole('button', { name: 'Finish' }))
    await waitFor(() => {
      expect(router.state.location.pathname).toBe('/')
    })
    expect(calls.prefs).toContainEqual({ setup_completed: true })
  })

  it('connect step returns to setup through the credential path', async () => {
    mock({ prefs: { timezone: 'Europe/Paris' }, brand: true })
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/setup' })
    await stepTitle('Connect an account')
    await user.click(screen.getByRole('button', { name: 'Connect an account' }))
    expect(router.state.location.pathname).toBe('/accounts/connect')
    await user.click(await screen.findByRole('link', { name: 'Connect' }))
    await user.type(await screen.findByLabelText(/Server/), 'pix.example')
    await user.click(screen.getByRole('button', { name: 'Check credentials' }))
    await user.click(await screen.findByRole('button', { name: 'Confirm' }))
    await wizardTitle()
    expect(router.state.location.pathname).toBe('/setup')
    expect(sessionStorage.getItem('postit.returnPath')).toBeNull()
    // Back on the account step, now done: it says how to go on.
    expect(await screen.findByText('You have an account connected.')).toBeInTheDocument()
    expect(screen.getByText('Select Finish to continue.')).toBeInTheDocument()
  })

  it('an account step not done yet shows no continue hint', async () => {
    mock({ prefs: { timezone: 'Europe/Paris' }, brand: true })
    renderRouted(routes, { route: '/setup' })
    await stepTitle('Connect an account')
    expect(screen.getByRole('button', { name: 'Connect an account' })).toBeInTheDocument()
    expect(screen.queryByText(/to continue\./)).toBeNull()
  })

  it('a return path left behind is dropped on a page outside the flows', async () => {
    mock({ prefs: { setup_completed_at: '2026-12-01T10:00:00Z' } })
    setReturnPath('/setup')
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/queue' })
    await screen.findByTestId('where')
    await router.navigate('/accounts/connect/p1')
    await user.type(await screen.findByLabelText(/Server/), 'pix.example')
    await user.click(screen.getByRole('button', { name: 'Check credentials' }))
    await user.click(await screen.findByRole('button', { name: 'Confirm' }))
    expect(await screen.findByTestId('where')).toHaveTextContent('accounts /accounts')
  })

  it('the OAuth round trip keeps the return path', async () => {
    mock({ prefs: { timezone: 'Europe/Paris' }, brand: true })
    setReturnPath('/setup')
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/accounts/connect' })
    await screen.findByRole('link', { name: 'Connect' })
    await router.navigate('/oauth-done?result=ok&connect_id=cid-9')
    await user.click(await screen.findByRole('button', { name: 'Cancel' }))
    await wizardTitle()
    expect(router.state.location.pathname).toBe('/setup')
  })

  it('connect step returns to setup through /oauth-done', async () => {
    mock({ prefs: { timezone: 'Europe/Paris' }, brand: true })
    setReturnPath('/setup')
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/oauth-done?result=ok&connect_id=cid-9' })
    await user.click(await screen.findByRole('button', { name: 'Cancel' }))
    await wizardTitle()
    expect(router.state.location.pathname).toBe('/setup')
  })
})

describe('a provider added from the wizard', () => {
  /** Adds a provider from the AI step; `test` is how its one connection test ends. */
  async function add(test: () => Response, setup: Setup = {}) {
    mock({ prefs: { timezone: 'Europe/Paris' }, brand: true, accounts: 1, ...setup })
    let added = 0
    server.use(
      http.get(`${API}/api/v1/ai/presets`, () =>
        HttpResponse.json([aiPresetFixture({ name: 'Llama Local', local: true })]),
      ),
      http.get(`${API}/api/v1/ai/providers`, () =>
        HttpResponse.json(Array.from({ length: added }, () => aiOwnerProviderFixture())),
      ),
      http.post(`${API}/api/v1/ai/providers`, () => {
        added += 1
        return HttpResponse.json(aiOwnerProviderFixture({ id: 'new-1' }), { status: 201 })
      }),
      http.post(`${API}/api/v1/ai/providers/new-1/test`, test),
    )
    const user = userEvent.setup()
    const { router } = renderRouted(
      [
        { path: '/setup', element: <SetupWizard /> },
        { path: '/ai/new', element: <AddProviderPage /> },
      ],
      { route: '/setup' },
    )
    if (setup.accounts === 0) await user.click(await screen.findByRole('button', { name: 'Skip' }))
    await user.click(await screen.findByRole('button', { name: 'Add an AI key' }))
    await user.click(await screen.findByRole('button', { name: 'Choose Llama Local' }))
    await user.click(await screen.findByRole('button', { name: 'Add provider' }))
    await waitFor(() => {
      expect(router.state.location.pathname).toBe('/setup')
    })
    expect(await stepTitle('Add an AI key')).toBeInTheDocument()
  }

  const refused = () => HttpResponse.json({ ok: false, reason: 'key_rejected', provider_message: 'Invalid API key' })

  it('says why its test failed, not that all is done', async () => {
    await add(refused)
    expect(await screen.findByText(/its connection test failed/)).toBeInTheDocument()
    expect(screen.getByText(/refused the key/)).toBeInTheDocument()
    expect(screen.getByText('Invalid API key')).toBeInTheDocument()
    expect(screen.queryByText('You have an AI provider added.')).toBeNull()
  })

  it('says when it could not be tested', async () => {
    await add(() => HttpResponse.json({ code: 'rate_limited' }, { status: 429 }))
    expect(await screen.findByText(/could not be tested/)).toBeInTheDocument()
    expect(screen.queryByText('You have an AI provider added.')).toBeNull()
  })

  it('is done when it answers', async () => {
    await add(() => HttpResponse.json({ ok: true, models_found: 3 }))
    expect(await screen.findByText('You have an AI provider added.')).toBeInTheDocument()
  })

  it('opens the AI step after a failed test even with an earlier step skipped', async () => {
    await add(refused, { accounts: 0 })
    expect(await screen.findByText(/refused the key/)).toBeInTheDocument()
  })
})

describe('the checklist', () => {
  function home() {
    return renderRouted(
      [
        {
          path: '/',
          element: (
            <>
              <HomePage />
              <SetupProbe />
            </>
          ),
        },
      ],
      { route: '/' },
    )
  }

  /** Waits until the checklist has what it decides on: after this, it shows or it never will. */
  async function setupRead() {
    await waitFor(() => {
      expect(screen.getByTestId('setup-data')).toHaveTextContent('ready')
    })
  }

  it('lists the undone items with links and hides them once dismissed', async () => {
    const calls = mock({ prefs: { setup_completed_at: '2026-12-01T10:00:00Z' }, ai: true, providers: 0 })
    const user = userEvent.setup()
    home()
    expect(await screen.findByRole('heading', { name: 'Finish setting up' })).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Describe your brand' })).toHaveAttribute('href', '/brand')
    expect(screen.getByRole('link', { name: 'Connect an account' })).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Add an AI key' })).toBeInTheDocument()
    // The language item is done once setup is finished.
    expect(screen.queryByRole('link', { name: 'Choose your time zone' })).toBeNull()
    await user.click(screen.getByRole('button', { name: 'Dismiss' }))
    await waitFor(() => {
      expect(screen.queryByRole('heading', { name: 'Finish setting up' })).toBeNull()
    })
    expect(calls.prefs).toContainEqual({ checklist_dismissed: true })
  })

  it('dismiss hides the checklist', async () => {
    mock({ prefs: { checklist_dismissed: true } })
    home()
    await setupRead()
    expect(screen.queryByRole('heading', { name: 'Finish setting up' })).toBeNull()
  })

  it('all done hides the checklist', async () => {
    mock({ prefs: { timezone: 'Europe/Paris' }, brand: true, accounts: 1 })
    home()
    await setupRead()
    expect(screen.queryByRole('heading', { name: 'Finish setting up' })).toBeNull()
  })

  it('no AI on the server leaves the AI item out', async () => {
    mock({ prefs: { timezone: 'Europe/Paris' }, brand: true })
    home()
    expect(await screen.findByRole('link', { name: 'Connect an account' })).toBeInTheDocument()
    expect(screen.queryByRole('link', { name: 'Add an AI key' })).toBeNull()
  })

  it('rtl render', async () => {
    document.documentElement.dir = 'rtl'
    mock({ ai: true, providers: 0 })
    home()
    expect(await screen.findByRole('heading', { name: 'Finish setting up' })).toBeInTheDocument()
    expect(screen.getAllByRole('link').length).toBeGreaterThan(2)
  })
})

describe('the wizard in rtl', () => {
  it('rtl render', async () => {
    document.documentElement.dir = 'rtl'
    mock()
    renderRouted(routes, { route: '/setup' })
    expect(await stepTitle('Time zone')).toBeInTheDocument()
  })
})
