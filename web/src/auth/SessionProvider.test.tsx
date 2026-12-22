import { act, render, screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { StrictMode } from 'react'
import { vi } from 'vitest'
import { useSession } from './session'
import { SessionProvider } from './SessionProvider'

// Every `events.addX` records its handler and returns an unsubscribe function, as
// oidc-client-ts does; `fire` calls the handlers registered for one event.
function fakeEvents() {
  const handlers: Record<string, ((...args: unknown[]) => void)[]> = {}
  const events = new Proxy(
    {},
    {
      get: (_, name: string) => (handler: (...args: unknown[]) => void) => {
        ;(handlers[name] ??= []).push(handler)
        return () => undefined
      },
    },
  )
  const fire = (name: string, ...args: unknown[]) => {
    for (const handler of handlers[name] ?? []) handler(...args)
  }
  return { events, fire }
}

beforeEach(() => {
  localStorage.clear()
})

function fakeManager({ signedIn = false, profile = { sub: 's' } }: { signedIn?: boolean; profile?: object } = {}) {
  const user = signedIn ? { access_token: 'a', expired: false, profile } : null
  const { events, fire } = fakeEvents()
  return {
    settings: {},
    events,
    fire,
    getUser: vi.fn(() => Promise.resolve(user)),
    signinSilent: vi.fn(() => Promise.reject(new Error('login_required'))),
    signinRedirect: vi.fn(() => Promise.resolve(undefined)),
    signoutRedirect: vi.fn(() => Promise.resolve(undefined)),
    removeUser: vi.fn(() => Promise.resolve(undefined)),
  }
}

function Probe() {
  const { status, notice } = useSession()
  return (
    <p>
      {status}|{notice ?? ''}
    </p>
  )
}

function SignOutButton() {
  const s = useSession()
  return (
    <button
      onClick={() => {
        s.signOut()
      }}
    >
      sign out
    </button>
  )
}

it('restores once per tab with a top-level prompt=none redirect, even under StrictMode', async () => {
  sessionStorage.clear()
  const um = fakeManager()
  render(
    <StrictMode>
      <SessionProvider userManager={um as never} expired={false}>
        <Probe />
      </SessionProvider>
    </StrictMode>,
  )
  await vi.waitFor(() => {
    expect(um.signinRedirect).toHaveBeenCalledTimes(1)
  })
  expect(um.signinRedirect).toHaveBeenCalledWith({ prompt: 'none', extraQueryParams: { ui_locales: 'en-US' } })
  expect(um.signinSilent).not.toHaveBeenCalled()
  expect(sessionStorage.getItem('postit.restoreAttempted')).toBe('1')
})

// Zitadel picks a session for prompt=none only when the browser holds exactly one session row,
// signed-out ones included; with two accounts used in one browser it answers
// interaction_required unless login_hint names the user.
it('names the remembered login on the restore, so the IdP can pick among several sessions', async () => {
  sessionStorage.clear()
  localStorage.setItem('postit.loginHint', 'member@postit.com')
  const um = fakeManager()
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
    </SessionProvider>,
  )
  await vi.waitFor(() => {
    expect(um.signinRedirect).toHaveBeenCalledTimes(1)
  })
  expect(um.signinRedirect).toHaveBeenCalledWith({
    prompt: 'none',
    login_hint: 'member@postit.com',
    extraQueryParams: { ui_locales: 'en-US' },
  })
})

it('remembers the login name of a signed-in user for the next restore', async () => {
  sessionStorage.clear()
  const um = fakeManager({ signedIn: true, profile: { sub: 's', preferred_username: 'member@postit.com' } })
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedIn|')).toBeInTheDocument()
  // The name is written by an effect after the render that shows the status; under load it can run a task later.
  await vi.waitFor(() => {
    expect(localStorage.getItem('postit.loginHint')).toBe('member@postit.com')
  })
})

it('signing out forgets the login name', async () => {
  sessionStorage.clear()
  const um = fakeManager({ signedIn: true, profile: { sub: 's', preferred_username: 'member@postit.com' } })
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <SignOutButton />
    </SessionProvider>,
  )
  await userEvent.click(await screen.findByRole('button', { name: 'sign out' }))
  expect(localStorage.getItem('postit.loginHint')).toBeNull()
})

it('does not redirect again once a restore was attempted in this tab', async () => {
  sessionStorage.setItem('postit.restoreAttempted', '1')
  const um = fakeManager()
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedOut|')).toBeInTheDocument()
  expect(um.signinRedirect).not.toHaveBeenCalled()
})

it('signing out marks the tab as restored, so the post-logout landing makes no hop', async () => {
  sessionStorage.clear()
  const um = fakeManager({ signedIn: true })
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <SignOutButton />
    </SessionProvider>,
  )
  await userEvent.click(await screen.findByRole('button', { name: 'sign out' }))
  expect(sessionStorage.getItem('postit.restoreAttempted')).toBe('1')
  expect(um.signoutRedirect).toHaveBeenCalledTimes(1)
})

it('tells the user their session expired', async () => {
  sessionStorage.setItem('postit.restoreAttempted', '1')
  render(
    <SessionProvider userManager={fakeManager() as never} expired>
      <Probe />
    </SessionProvider>,
  )
  expect(await screen.findByText(/signedOut\|Your session expired/)).toBeInTheDocument()
})

it('a session lost while signed in shows the expired notice and makes no automatic redirect', async () => {
  sessionStorage.clear()
  const um = fakeManager({ signedIn: true })
  const { rerender } = render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedIn|')).toBeInTheDocument()
  // What authFetch does after a 401 it cannot renew: drop the user, report expired.
  act(() => {
    um.fire('addUserUnloaded')
  })
  rerender(
    <SessionProvider userManager={um as never} expired>
      <Probe />
    </SessionProvider>,
  )
  expect(await screen.findByText(/signedOut\|Your session expired/)).toBeInTheDocument()
  expect(um.signinRedirect).not.toHaveBeenCalled()
})

describe('a callback in a tab that never started the sign-in (an emailed link opened in a new tab)', () => {
  const RECOVER_KEY = 'postit.callbackRecoveryAttempted'
  const LOST = new Error('No matching state found in storage')

  beforeEach(() => {
    sessionStorage.clear()
    window.history.replaceState({}, '', '/auth/callback?code=c&state=s')
  })
  afterEach(() => {
    vi.restoreAllMocks()
    sessionStorage.clear()
    window.history.replaceState({}, '', '/')
  })

  function callbackManager(callback: () => Promise<unknown>) {
    return { ...fakeManager(), signinCallback: vi.fn(callback) }
  }
  const failing = (error: Error) => callbackManager(() => Promise.reject(error))
  const show = (um: object) =>
    render(
      <StrictMode>
        <SessionProvider userManager={um as never} expired={false}>
          <Probe />
        </SessionProvider>
      </StrictMode>,
    )

  it('starts one fresh ordinary sign-in and stays loading, even under StrictMode', async () => {
    sessionStorage.setItem('postit.returnTo', '/queue')
    localStorage.setItem('postit.loginHint', 'member@postit.com')
    const um = failing(LOST)
    show(um)
    await vi.waitFor(() => {
      expect(um.signinRedirect).toHaveBeenCalled()
    })
    await act(() => Promise.resolve())
    expect(um.signinRedirect).toHaveBeenCalledTimes(1)
    // No prompt=none and no login_hint: without a session at the IdP, the person gets its login page.
    expect(um.signinRedirect).toHaveBeenCalledWith({ extraQueryParams: { ui_locales: 'en-US' } })
    expect(screen.getByText('loading|')).toBeInTheDocument()
    expect(sessionStorage.getItem(RECOVER_KEY)).toBe('1')
    expect(sessionStorage.getItem('postit.returnTo')).toBe('/')
  })

  it('shows the notice the second time in the same tab, so it cannot loop', async () => {
    sessionStorage.setItem(RECOVER_KEY, '1')
    const um = failing(LOST)
    show(um)
    expect(await screen.findByText(/signedOut\|Sign-in could not be completed/)).toBeInTheDocument()
    expect(um.signinRedirect).not.toHaveBeenCalled()
  })

  it('shows the notice when the fresh sign-in cannot start', async () => {
    const um = failing(LOST)
    um.signinRedirect.mockRejectedValue(new Error('offline'))
    show(um)
    expect(await screen.findByText(/signedOut\|Sign-in could not be completed/)).toBeInTheDocument()
    expect(um.signinRedirect).toHaveBeenCalledTimes(1)
  })

  it('never redirects when storage is blocked', async () => {
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new Error('blocked')
    })
    const um = failing(LOST)
    show(um)
    expect(await screen.findByText(/signedOut\|Sign-in could not be completed/)).toBeInTheDocument()
    expect(um.signinRedirect).not.toHaveBeenCalled()
  })

  it.each([
    ['an IdP refusal', Object.assign(new Error('access_denied'), { error: 'access_denied' }), /Sign-in was|denied/i],
    ['another state error', new Error('State does not match'), /Sign-in could not be completed/],
  ])('does not redirect on %s', async (_, error, notice) => {
    const um = failing(error)
    show(um)
    expect(await screen.findByText(/^signedOut\|./)).toHaveTextContent(notice)
    expect(um.signinRedirect).not.toHaveBeenCalled()
    expect(sessionStorage.getItem(RECOVER_KEY)).toBeNull()
  })

  it('a completed sign-in allows a later recovery in the same tab', async () => {
    sessionStorage.setItem(RECOVER_KEY, '1')
    show({ ...fakeManager({ signedIn: true }), signinCallback: vi.fn(() => Promise.resolve(undefined)) })
    expect(await screen.findByText('signedIn|')).toBeInTheDocument()
    await vi.waitFor(() => {
      expect(sessionStorage.getItem(RECOVER_KEY)).toBeNull()
    })
  })
})
