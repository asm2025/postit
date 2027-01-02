import { QueryClientProvider } from '@tanstack/react-query'
import { http, HttpResponse } from 'msw'
import { render } from '@testing-library/react'
import type { ReactElement } from 'react'
import { createMemoryRouter, Outlet, Route, RouterProvider, Routes, type RouteObject } from 'react-router'
import { ApiContext } from '@/api/ApiContext'
import { createApiClient } from '@/api/client'
import { createQueryClient } from '@/api/queryClient'
import { SessionContext, type Session, type SessionStatus } from '@/auth/session'
import { ConfigContext } from '@/config/ConfigContext'
import { NO_LEGAL_PAGES, type LegalPages } from '@/config/runtime'
import { ClockProvider, systemClock, type Clock } from '@/lib/clock'
import { setActAs } from '@/workspace/store'
import { WorkspaceScope } from '@/workspace/WorkspaceProvider'
import { API, delegatedWorkspaceFixture, ownWorkspaceFixture, type Workspace } from './fixtures'
import { server } from './server'

export interface RenderOptions {
  route?: string
  status?: SessionStatus
  session?: Partial<Session>
  /** Route table; defaults to the element at `*`. */
  routes?: ReactElement
  /** Acts in this owner's workspace, as a tab that switched to it does. */
  actAs?: string
  /** What `GET /me/workspaces` answers; with `actAs`, the own workspace and a `publish` grant to that owner. */
  workspaces?: Workspace[]
  /** The time source for `useNow`; tests pass a `createTestClock` to move time by hand. */
  clock?: Clock
  /** The deployment environment the runtime config names; `development` by default. */
  env?: string
  /** Configured legal pages; all false by default. */
  legal?: Partial<LegalPages>
}

export function makeSession(status: SessionStatus, over: Partial<Session> = {}): Session {
  return { status, notice: null, signIn: () => undefined, signOut: () => undefined, ...over }
}

/** What every render shares: the query client, the API, the session, and the contexts around the router. */
function harness(opts: RenderOptions) {
  const queryClient = createQueryClient({ retry: false })
  if (opts.actAs !== undefined) setActAs(opts.actAs)
  const workspaces =
    opts.workspaces ?? (opts.actAs ? [ownWorkspaceFixture(), delegatedWorkspaceFixture(opts.actAs)] : null)
  if (workspaces) server.use(http.get(`${API}/api/v1/me/workspaces`, () => HttpResponse.json(workspaces)))
  const api = createApiClient(API, {
    getAccessToken: () => 'test-token',
    renew: () => Promise.resolve(null),
    signOut: () => undefined,
  })
  const session = makeSession(opts.status ?? 'signedIn', opts.session)
  // The app mounts the workspace provider only for a signed-in user; so does the harness.
  const signedIn = session.status === 'signedIn'
  const providers = (children: ReactElement) => (
    <QueryClientProvider client={queryClient}>
      <ConfigContext.Provider
        value={{
          runtime: { API_BASE_URL: API, ENV: opts.env ?? 'development' },
          auth: {
            issuer: 'https://idp.test',
            client_id: 'c',
            scopes: ['openid'],
            legal: { ...NO_LEGAL_PAGES, ...opts.legal },
          },
        }}
      >
        <ApiContext.Provider value={api}>
          <SessionContext.Provider value={session}>
            <ClockProvider clock={opts.clock ?? systemClock}>{children}</ClockProvider>
          </SessionContext.Provider>
        </ApiContext.Provider>
      </ConfigContext.Provider>
    </QueryClientProvider>
  )
  return { queryClient, providers, signedIn }
}

export function renderApp(ui: ReactElement | null, opts: RenderOptions = {}) {
  const { providers, signedIn } = harness(opts)
  const tree = opts.routes ?? (
    <Routes>
      <Route path="*" element={ui} />
    </Routes>
  )
  // A data router, as in the app: the shell reads the matched routes' handles, which needs one. The tree's own
  // `<Routes>` sit under its catch-all route.
  const router = createMemoryRouter(
    [{ path: '*', element: signedIn ? <WorkspaceScope>{tree}</WorkspaceScope> : tree }],
    { initialEntries: [opts.route ?? '/'] },
  )
  return render(providers(<RouterProvider router={router} />))
}

/**
 * `renderApp` on a data router, for a page that blocks navigation (`useBlocker` needs one). Routes are route
 * objects; the workspace provider sits above them, as in the app.
 */
export function renderRouted(routes: RouteObject[], opts: RenderOptions = {}) {
  const { providers, signedIn } = harness(opts)
  const router = createMemoryRouter(
    [
      {
        element: signedIn ? (
          <WorkspaceScope>
            <Outlet />
          </WorkspaceScope>
        ) : (
          <Outlet />
        ),
        children: routes,
      },
    ],
    { initialEntries: [opts.route ?? '/'] },
  )
  return { router, ...render(providers(<RouterProvider router={router} />)) }
}
