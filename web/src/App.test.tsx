import { useQueryClient, type QueryClient } from '@tanstack/react-query'
import { render, screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { createMemoryRouter } from 'react-router'
import { vi } from 'vitest'
import { App } from './App'
import { useSession } from './auth/session'

let cache: QueryClient | undefined

/** Exposes the app's query cache, as any page sees it, and signs out. */
function Page() {
  const queryClient = useQueryClient()
  const session = useSession()
  return (
    <>
      <p>{session.status}</p>
      <button
        onClick={() => {
          cache = queryClient
          queryClient.setQueryData(['contacts'], 'private')
          session.signOut()
        }}
      >
        sign out
      </button>
    </>
  )
}

vi.mock('@/routes', () => ({
  createRouter: () => createMemoryRouter([{ path: '*', element: <Page /> }]),
}))

it('drops the cached data when sign-out can end only the local session', async () => {
  vi.stubGlobal(
    'fetch',
    vi.fn(() => Promise.reject(new TypeError('Failed to fetch'))),
  )
  vi.stubGlobal('matchMedia', () => ({ matches: false, addEventListener: vi.fn(), removeEventListener: vi.fn() }))
  let unloaded: (() => void)[] = []
  const on = () => () => undefined
  const user = { access_token: 'a', expired: false, profile: { sub: 's' } }
  const userManager = {
    settings: { metadataUrl: 'https://idp.test/.well-known/openid-configuration' },
    events: {
      addUserLoaded: on,
      addUserUnloaded: (cb: () => void) => {
        unloaded = [...unloaded, cb]
        return () => undefined
      },
      removeUserLoaded: on,
      removeUserUnloaded: on,
      addUserSignedOut: on,
      removeUserSignedOut: on,
      addUserSessionChanged: on,
      removeUserSessionChanged: on,
      addSilentRenewError: on,
      removeSilentRenewError: on,
    },
    getUser: () => Promise.resolve(user),
    removeUser: () => {
      unloaded.forEach((cb) => {
        cb()
      })
      return Promise.resolve()
    },
  }
  const config = {
    runtime: { API_BASE_URL: 'https://api.test', ENV: 'development' },
    auth: {
      issuer: 'https://idp.test',
      client_id: 'postit-app',
      scopes: ['openid'],
      legal: { privacy: false, terms: false, data_deletion: false },
    },
  }
  render(<App config={config as never} userManager={userManager as never} />)
  expect(await screen.findByText('signedIn')).toBeInTheDocument()
  await userEvent.click(screen.getByRole('button', { name: 'sign out' }))
  expect(await screen.findByText('signedOut')).toBeInTheDocument()
  await vi.waitFor(() => {
    expect(cache?.getQueryData(['contacts'])).toBeUndefined()
  })
})
