import { useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import type { UserManager } from 'oidc-client-ts'
import { useTranslation } from 'react-i18next'
import { AuthProvider, useAuth } from 'react-oidc-context'
import { currentLocale } from '@/i18n'
import {
  authErrorMessage,
  CALLBACK_RECOVERY_KEY,
  claimCallbackRecovery,
  isMissingStateError,
  LOGIN_HINT_KEY,
  RESTORE_KEY,
  RETURN_TO_KEY,
  SessionContext,
  type Session,
} from './session'

interface Props {
  userManager: UserManager
  /** Set by the API layer when a 401 could not be renewed. */
  expired: boolean
  /** Runs after a sign-out that ended only the local session: this page stays, so its cached data must go. */
  onLocalSignOut?: () => void
  children: ReactNode
}

/** How long the sign-in service may take to answer before sign-in and sign-out stop waiting for it. */
const REACHABLE_TIMEOUT_MS = 5000

/** Whether this tab opens a restore redirect: the browser signed in before and has not tried yet. */
function restoreEligible(): boolean {
  try {
    return localStorage.getItem(LOGIN_HINT_KEY) !== null && sessionStorage.getItem(RESTORE_KEY) !== '1'
  } catch {
    return false
  }
}

/**
 * Confirms the sign-in service answers its discovery document before redirecting. oidc-client-ts
 * caches metadata for the page's lifetime, so after a sign-in its redirect would skip discovery
 * and land on the IdP's 502 page when the service is down. A service that never answers counts as
 * down, so it cannot hold a sign-out back.
 */
async function signInServiceReachable(userManager: UserManager): Promise<void> {
  const response = await fetch(userManager.settings.metadataUrl, {
    cache: 'no-store',
    signal: AbortSignal.timeout(REACHABLE_TIMEOUT_MS),
  })
  if (!response.ok) throw new Error(`discovery answered ${String(response.status)}`)
}

function signInFailureNotice(error: unknown): 'failed' | 'unreachable' {
  // A DOMException is blocked storage, except the one a timed-out request raises.
  return error instanceof DOMException && error.name !== 'TimeoutError' ? 'failed' : 'unreachable'
}

function Adapter({ userManager, expired, onLocalSignOut, children }: Props) {
  const auth = useAuth()
  const { t } = useTranslation()
  const expiredText = t('errors.unauthenticated')
  const unreachableText = t('auth.unreachable')
  const failedText = t('auth.failed')
  const signOutUnreachableText = t('auth.signOutUnreachable')
  // A ref, not state: StrictMode runs effects twice in development, and two restores
  // would redirect twice.
  const started = useRef(false)
  const [restoring, setRestoring] = useState(restoreEligible)
  const [signInNotice, setSignInNotice] = useState<'failed' | 'unreachable' | 'signOutUnreachable' | null>(null)
  const onCallback = window.location.pathname === '/auth/callback'
  // Once signed in, losing the session later in this page (a 401 that could not be renewed)
  // must not restore automatically: the user sees the expired notice, and an IdP whose
  // tokens the API refuses cannot loop. Set during render, React's derived-state pattern.
  const [wasSignedIn, setWasSignedIn] = useState(false)
  if (auth.isAuthenticated && !wasSignedIn) setWasSignedIn(true)

  useEffect(() => {
    // On /auth/callback the provider is completing a redirect sign-in itself.
    if (started.current || wasSignedIn || auth.isLoading || auth.isAuthenticated || onCallback) return
    started.current = true
    let loginHint: string | null = null
    let restore = false
    try {
      loginHint = localStorage.getItem(LOGIN_HINT_KEY)
      // Without a hint this browser never signed in; show postit's own sign-in page.
      if (loginHint !== null && sessionStorage.getItem(RESTORE_KEY) !== '1') {
        sessionStorage.setItem(RESTORE_KEY, '1')
        sessionStorage.setItem(RETURN_TO_KEY, window.location.pathname + window.location.search)
        restore = true
      }
    } catch {
      /* storage blocked: never redirect, so a blocked store cannot loop */
    }
    if (!restore) {
      // Storage can change after the first render read it (a sign-out in another tab), so
      // `restoring` may still be true here.
      queueMicrotask(() => {
        setRestoring(false)
      })
      return
    }
    // Login V2 ignores prompt=none, and answers 400 with raw JSON when it holds a session for
    // another user (zitadel/zitadel#12165). An ordinary redirect restores the session without a
    // page when the IdP still has it, and shows its password page otherwise.
    void userManager
      .signinRedirect({
        ...(loginHint ? { login_hint: loginHint } : {}),
        extraQueryParams: { ui_locales: currentLocale() },
      })
      .catch((error: unknown) => {
        setRestoring(false)
        setSignInNotice(signInFailureNotice(error))
      })
  }, [auth.isLoading, auth.isAuthenticated, wasSignedIn, onCallback, userManager])

  const loginName = auth.user?.profile.preferred_username
  useEffect(() => {
    // A real sign-in makes the next reload eligible for a restore again, naming this user.
    // An empty value still means this browser has signed in before.
    if (auth.isAuthenticated) {
      try {
        sessionStorage.removeItem(RESTORE_KEY)
        sessionStorage.removeItem(CALLBACK_RECOVERY_KEY)
        localStorage.setItem(LOGIN_HINT_KEY, loginName ?? '')
      } catch {
        /* ignore */
      }
    }
  }, [auth.isAuthenticated, loginName])

  // Only a failed redirect callback is shown; renewal errors surface as 401s instead.
  // react-oidc-context 3.x tags errors with `source`; check the installed version.
  const callbackError =
    auth.error && (auth.error as { source?: string }).source === 'signinCallback' ? auth.error : null
  const innerError = callbackError ? ((callbackError as { innerError?: unknown }).innerError ?? callbackError) : null

  // The sign-in state is per tab (sessionStorage), so a sign-in that ends in another tab cannot
  // be completed here. Start a fresh one instead, once per tab: the IdP's session completes it,
  // or the IdP asks for a login. The response this tab did not ask for is never redeemed.
  const missingState = isMissingStateError(innerError)
  const recoveryStarted = useRef(false)
  const [canRecover, setCanRecover] = useState(true)
  const recovering = missingState && canRecover
  useEffect(() => {
    if (!missingState || recoveryStarted.current) return
    recoveryStarted.current = true
    const restart = async () => {
      if (!claimCallbackRecovery()) return false
      await userManager.signinRedirect({ extraQueryParams: { ui_locales: currentLocale() } })
      return true
    }
    void restart()
      .catch(() => false)
      .then((started) => {
        if (!started) setCanRecover(false)
      })
  }, [missingState, userManager])

  // Back from the login page: the browser may restore postit from its back/forward cache with
  // `restoring` still true, and Gate would show "Loading" until a reload. Listen for `pageshow`
  // rather than the redirect promise: oidc-client-ts 3.5.0 resolves signinRedirect on any
  // `pageshow`, the first page load included.
  useEffect(() => {
    const onPageShow = (event: PageTransitionEvent) => {
      if (!event.persisted) return
      setRestoring(false)
      setCanRecover(false)
    }
    window.addEventListener('pageshow', onPageShow)
    return () => {
      window.removeEventListener('pageshow', onPageShow)
    }
  }, [])

  const session = useMemo<Session>(() => {
    const status = auth.isAuthenticated
      ? 'signedIn'
      : auth.isLoading || recovering || (restoring && !onCallback && !wasSignedIn)
        ? 'loading'
        : 'signedOut'
    const notice =
      status !== 'signedOut'
        ? null
        : signInNotice === 'signOutUnreachable'
          ? signOutUnreachableText
          : signInNotice === 'unreachable'
            ? unreachableText
            : signInNotice === 'failed'
              ? failedText
              : innerError
                ? authErrorMessage(innerError)
                : expired
                  ? expiredText
                  : null
    return {
      status,
      notice,
      signIn: (returnTo) => {
        setSignInNotice(null)
        try {
          sessionStorage.setItem(RETURN_TO_KEY, returnTo ?? '/')
        } catch {
          /* private mode: fall back to the home page */
        }
        void signInServiceReachable(userManager)
          .then(() => userManager.signinRedirect({ extraQueryParams: { ui_locales: currentLocale() } }))
          .catch((error: unknown) => {
            setSignInNotice(signInFailureNotice(error))
          })
      },
      // Ends the IdP session too; post_logout_redirect_uri brings the user back to `/`.
      // Marks the tab first, so the landing on `/` does not restore: Login V2 ignores
      // prompt=none, so an ordinary redirect could sign the user back in if the IdP kept its
      // session. When the IdP cannot be reached, end only postit's local session and say so.
      signOut: () => {
        try {
          sessionStorage.setItem(RESTORE_KEY, '1')
          localStorage.removeItem(LOGIN_HINT_KEY)
        } catch {
          /* ignore */
        }
        const endLocalSession = () => {
          setSignInNotice('signOutUnreachable')
          void userManager
            .removeUser()
            .catch(() => undefined)
            .then(onLocalSignOut)
        }
        void signInServiceReachable(userManager)
          .then(() => userManager.signoutRedirect())
          .catch(endLocalSession)
      },
    }
  }, [
    auth.isAuthenticated,
    auth.isLoading,
    restoring,
    wasSignedIn,
    onCallback,
    innerError,
    recovering,
    expired,
    userManager,
    onLocalSignOut,
    signInNotice,
    // These also change with the screen language, which re-renders the notice
    expiredText,
    unreachableText,
    failedText,
    signOutUnreachableText,
  ])
  return <SessionContext.Provider value={session}>{children}</SessionContext.Provider>
}

/** Drops `code`/`state` from the URL once the redirect sign-in has been processed. */
function clearCallbackParams() {
  window.history.replaceState({}, document.title, window.location.pathname)
}

export function SessionProvider({ userManager, expired, onLocalSignOut, children }: Props) {
  return (
    <AuthProvider userManager={userManager} onSigninCallback={clearCallbackParams}>
      <Adapter userManager={userManager} expired={expired} onLocalSignOut={onLocalSignOut}>
        {children}
      </Adapter>
    </AuthProvider>
  )
}
