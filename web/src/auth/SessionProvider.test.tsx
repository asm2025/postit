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
  vi.stubGlobal(
    'fetch',
    vi.fn(() => Promise.resolve(new Response('{}', { status: 200 }))),
  )
})

function fakeManager({ signedIn = false, profile = { sub: 's' } }: { signedIn?: boolean; profile?: object } = {}) {
  const user = signedIn ? { access_token: 'a', expired: false, profile } : null
  const { events, fire } = fakeEvents()
  return {
    settings: {
      authority: 'https://idp.test',
      metadataUrl: 'https://idp.test/.well-known/openid-configuration',
    },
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

function SignInButton() {
  const s = useSession()
  return (
    <button
      onClick={() => {
        s.signIn()
      }}
    >
      sign in
    </button>
  )
}

it('restores once per tab with an ordinary redirect, even under StrictMode', async () => {
  sessionStorage.clear()
  localStorage.setItem('postit.loginHint', 'member@postit.com')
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
  expect(um.signinRedirect).toHaveBeenCalledWith({
    login_hint: 'member@postit.com',
    extraQueryParams: { ui_locales: 'en-US' },
  })
  expect(um.signinSilent).not.toHaveBeenCalled()
  expect(sessionStorage.getItem('postit.restoreAttempted')).toBe('1')
})

it('never sends prompt=none', async () => {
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
  const firstCall = um.signinRedirect.mock.calls[0] as unknown[] | undefined
  expect(firstCall?.[0]).not.toHaveProperty('prompt')
})

it('a browser that never signed in shows the sign-in page without a redirect', async () => {
  sessionStorage.clear()
  const um = fakeManager()
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedOut|')).toBeInTheDocument()
  expect(um.signinRedirect).not.toHaveBeenCalled()
})

it('restores without a hint when the provider sent no login name', async () => {
  sessionStorage.clear()
  localStorage.setItem('postit.loginHint', '')
  const um = fakeManager()
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
    </SessionProvider>,
  )
  await vi.waitFor(() => {
    expect(um.signinRedirect).toHaveBeenCalledTimes(1)
  })
  expect(um.signinRedirect).toHaveBeenCalledWith({ extraQueryParams: { ui_locales: 'en-US' } })
})

it('remembers a sign-in that has no login name', async () => {
  sessionStorage.clear()
  const um = fakeManager({ signedIn: true, profile: { sub: 's' } })
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedIn|')).toBeInTheDocument()
  // The name is written by an effect after the render that shows the status; under load it can run a task later.
  await vi.waitFor(() => {
    expect(localStorage.getItem('postit.loginHint')).toBe('')
  })
})

it('says the sign-in service cannot be reached when a restore cannot start', async () => {
  sessionStorage.clear()
  localStorage.setItem('postit.loginHint', 'member@postit.com')
  const um = fakeManager()
  um.signinRedirect.mockRejectedValue(new TypeError('Failed to fetch'))
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedOut|The sign-in service cannot be reached. Try again.')).toBeInTheDocument()
})

it('a DOMException shows the generic sign-in failure', async () => {
  sessionStorage.clear()
  localStorage.setItem('postit.loginHint', 'member@postit.com')
  const um = fakeManager()
  um.signinRedirect.mockRejectedValue(new DOMException('blocked'))
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedOut|Sign-in failed. Try again.')).toBeInTheDocument()
})

it('the unreachable notice wins over the expired one', async () => {
  sessionStorage.clear()
  localStorage.setItem('postit.loginHint', 'member@postit.com')
  const um = fakeManager()
  um.signinRedirect.mockRejectedValue(new TypeError('Failed to fetch'))
  render(
    <SessionProvider userManager={um as never} expired>
      <Probe />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedOut|The sign-in service cannot be reached. Try again.')).toBeInTheDocument()
})

it('does not redirect Sign in when discovery is unreachable', async () => {
  sessionStorage.clear()
  sessionStorage.setItem('postit.restoreAttempted', '1')
  const fetchMock = vi.fn(() => Promise.reject(new TypeError('Failed to fetch')))
  vi.stubGlobal('fetch', fetchMock)
  const um = fakeManager()
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
      <SignInButton />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedOut|')).toBeInTheDocument()
  await userEvent.click(screen.getByRole('button', { name: 'sign in' }))
  expect(await screen.findByText('signedOut|The sign-in service cannot be reached. Try again.')).toBeInTheDocument()
  expect(fetchMock).toHaveBeenCalledWith(
    'https://idp.test/.well-known/openid-configuration',
    expect.objectContaining({ cache: 'no-store' }),
  )
  expect(um.signinRedirect).not.toHaveBeenCalled()
})

it('does not redirect Sign in when discovery answers 502', async () => {
  sessionStorage.clear()
  sessionStorage.setItem('postit.restoreAttempted', '1')
  vi.stubGlobal(
    'fetch',
    vi.fn(() => Promise.resolve(new Response('Bad Gateway', { status: 502 }))),
  )
  const um = fakeManager()
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
      <SignInButton />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedOut|')).toBeInTheDocument()
  await userEvent.click(screen.getByRole('button', { name: 'sign in' }))
  expect(await screen.findByText('signedOut|The sign-in service cannot be reached. Try again.')).toBeInTheDocument()
  expect(um.signinRedirect).not.toHaveBeenCalled()
})

it('says so when Sign in cannot start, and clears it on the next try', async () => {
  sessionStorage.clear()
  sessionStorage.setItem('postit.restoreAttempted', '1')
  const um = fakeManager()
  um.signinRedirect.mockRejectedValueOnce(new TypeError('Failed to fetch'))
  um.signinRedirect.mockImplementationOnce(() => new Promise(() => undefined))
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
      <SignInButton />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedOut|')).toBeInTheDocument()
  const button = screen.getByRole('button', { name: 'sign in' })
  await userEvent.click(button)
  expect(await screen.findByText('signedOut|The sign-in service cannot be reached. Try again.')).toBeInTheDocument()
  await userEvent.click(button)
  await vi.waitFor(() => {
    expect(screen.getByText('signedOut|')).toBeInTheDocument()
  })
})

it('Back from the login page shows the sign-in page', async () => {
  sessionStorage.clear()
  localStorage.setItem('postit.loginHint', 'member@postit.com')
  const um = fakeManager()
  um.signinRedirect.mockImplementation(() => new Promise(() => undefined))
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
    </SessionProvider>,
  )
  await vi.waitFor(() => {
    expect(um.signinRedirect).toHaveBeenCalledTimes(1)
  })
  expect(screen.getByText('loading|')).toBeInTheDocument()
  act(() => {
    window.dispatchEvent(Object.assign(new Event('pageshow'), { persisted: true }))
  })
  expect(screen.getByText('signedOut|')).toBeInTheDocument()
  expect(um.signinRedirect).toHaveBeenCalledTimes(1)
})

it('an ordinary page load does not end a restore', async () => {
  sessionStorage.clear()
  localStorage.setItem('postit.loginHint', 'member@postit.com')
  const um = fakeManager()
  um.signinRedirect.mockImplementation(() => new Promise(() => undefined))
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
    </SessionProvider>,
  )
  await vi.waitFor(() => {
    expect(um.signinRedirect).toHaveBeenCalledTimes(1)
  })
  act(() => {
    window.dispatchEvent(Object.assign(new Event('pageshow'), { persisted: false }))
  })
  expect(screen.getByText('loading|')).toBeInTheDocument()
  expect(um.signinRedirect).toHaveBeenCalledTimes(1)
})

it('signing out ends the local session when the sign-in service is down', async () => {
  sessionStorage.clear()
  const um = fakeManager({ signedIn: true, profile: { sub: 's', preferred_username: 'member@postit.com' } })
  um.signoutRedirect.mockRejectedValue(new TypeError('Failed to fetch'))
  um.removeUser.mockImplementation(() => {
    um.fire('addUserUnloaded')
    return Promise.resolve(undefined)
  })
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
      <SignOutButton />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedIn|')).toBeInTheDocument()
  await userEvent.click(screen.getByRole('button', { name: 'sign out' }))
  expect(
    await screen.findByText(
      'signedOut|You are signed out of postit, but the sign-in service could not be reached, so its own session may still be open.',
    ),
  ).toBeInTheDocument()
  expect(um.removeUser).toHaveBeenCalledTimes(1)
  expect(um.signinRedirect).not.toHaveBeenCalled()
})

it('ends the local session without redirecting when discovery is unreachable at sign out', async () => {
  sessionStorage.clear()
  vi.stubGlobal(
    'fetch',
    vi.fn(() => Promise.reject(new TypeError('Failed to fetch'))),
  )
  const um = fakeManager({ signedIn: true, profile: { sub: 's', preferred_username: 'member@postit.com' } })
  um.removeUser.mockImplementation(() => {
    um.fire('addUserUnloaded')
    return Promise.resolve(undefined)
  })
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
      <SignOutButton />
    </SessionProvider>,
  )
  expect(await screen.findByText('signedIn|')).toBeInTheDocument()
  await userEvent.click(screen.getByRole('button', { name: 'sign out' }))
  expect(
    await screen.findByText(
      'signedOut|You are signed out of postit, but the sign-in service could not be reached, so its own session may still be open.',
    ),
  ).toBeInTheDocument()
  expect(um.removeUser).toHaveBeenCalledTimes(1)
  expect(um.signoutRedirect).not.toHaveBeenCalled()
})

describe('a sign-in service that accepts the connection and never answers', () => {
  afterEach(() => {
    vi.restoreAllMocks()
  })

  /** A fetch that settles only when its signal aborts, and the timer that aborts it. */
  function hangingFetch() {
    const timer = new AbortController()
    vi.spyOn(AbortSignal, 'timeout').mockReturnValue(timer.signal)
    const fetchMock = vi.fn(
      (_url: string, init?: RequestInit) =>
        new Promise<Response>((_resolve, reject) => {
          init?.signal?.addEventListener('abort', () => {
            reject(timer.signal.reason as DOMException)
          })
        }),
    )
    vi.stubGlobal('fetch', fetchMock)
    const expire = () => {
      act(() => {
        timer.abort(new DOMException('The operation timed out.', 'TimeoutError'))
      })
    }
    return { fetchMock, expire }
  }

  it('ends the local session once the check times out at sign out', async () => {
    sessionStorage.clear()
    const { fetchMock, expire } = hangingFetch()
    const um = fakeManager({ signedIn: true, profile: { sub: 's', preferred_username: 'member@postit.com' } })
    um.removeUser.mockImplementation(() => {
      um.fire('addUserUnloaded')
      return Promise.resolve(undefined)
    })
    render(
      <SessionProvider userManager={um as never} expired={false}>
        <Probe />
        <SignOutButton />
      </SessionProvider>,
    )
    expect(await screen.findByText('signedIn|')).toBeInTheDocument()
    await userEvent.click(screen.getByRole('button', { name: 'sign out' }))
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expire()
    expect(await screen.findByText(/^signedOut\|You are signed out of postit, but/)).toBeInTheDocument()
    expect(um.signoutRedirect).not.toHaveBeenCalled()
  })

  it('says the service cannot be reached once the check times out at sign in', async () => {
    sessionStorage.clear()
    const { fetchMock, expire } = hangingFetch()
    const um = fakeManager()
    render(
      <SessionProvider userManager={um as never} expired={false}>
        <Probe />
        <SignInButton />
      </SessionProvider>,
    )
    expect(await screen.findByText('signedOut|')).toBeInTheDocument()
    await userEvent.click(screen.getByRole('button', { name: 'sign in' }))
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expire()
    expect(await screen.findByText('signedOut|The sign-in service cannot be reached. Try again.')).toBeInTheDocument()
    expect(um.signinRedirect).not.toHaveBeenCalled()
  })
})

it.each([
  [
    'signs out',
    () => {
      localStorage.removeItem('postit.loginHint')
    },
  ],
  [
    'has its restore marked as tried',
    () => {
      sessionStorage.setItem('postit.restoreAttempted', '1')
    },
  ],
])('never stays on loading when the browser %s while the page is starting', async (_, change) => {
  sessionStorage.clear()
  localStorage.setItem('postit.loginHint', 'member@postit.com')
  const um = fakeManager()
  let answer: (user: null) => void = () => undefined
  um.getUser.mockImplementation(
    () =>
      new Promise((resolve) => {
        answer = resolve
      }),
  )
  render(
    <SessionProvider userManager={um as never} expired={false}>
      <Probe />
    </SessionProvider>,
  )
  await vi.waitFor(() => {
    expect(um.getUser).toHaveBeenCalled()
  })
  change()
  answer(null)
  expect(await screen.findByText('signedOut|')).toBeInTheDocument()
  expect(um.signinRedirect).not.toHaveBeenCalled()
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
  localStorage.setItem('postit.loginHint', 'member@postit.com')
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
  localStorage.setItem('postit.loginHint', 'member@postit.com')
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

  it('Back during callback recovery shows the notice', async () => {
    const um = failing(LOST)
    um.signinRedirect.mockImplementation(() => new Promise(() => undefined))
    show(um)
    await vi.waitFor(() => {
      expect(um.signinRedirect).toHaveBeenCalledTimes(1)
    })
    expect(screen.getByText('loading|')).toBeInTheDocument()
    act(() => {
      window.dispatchEvent(Object.assign(new Event('pageshow'), { persisted: true }))
    })
    expect(await screen.findByText('signedOut|Sign-in could not be completed. Try again.')).toBeInTheDocument()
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
