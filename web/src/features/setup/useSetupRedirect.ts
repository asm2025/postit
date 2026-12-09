import { useEffect } from 'react'
import { useLocation, useNavigate } from 'react-router'
import { useMe } from '@/features/me/useMe'
import { usePreferences } from '@/features/me/usePreferences'
import { takeReturnPath } from './returnPath'
import { useAccess } from '@/workspace/useAccess'

const FIRED_KEY = 'postit.setupRedirected'

/** The pages a first-run user is in the middle of something on, or that are the setup itself. */
function exempt(pathname: string): boolean {
  return (
    pathname === '/setup' ||
    pathname === '/oauth-done' ||
    pathname === '/ai/new' ||
    pathname === '/accounts/connect' ||
    pathname.startsWith('/accounts/connect/')
  )
}

/**
 * The pages a stored return path may sit on: the wizard and the connect and add-provider flows, including the
 * OAuth round trip through `/oauth-done`. On any other page the path is stale and must not redirect a later connection.
 */
function inFlow(pathname: string): boolean {
  return exempt(pathname)
}

function alreadyFired(): boolean {
  try {
    return sessionStorage.getItem(FIRED_KEY) === '1'
  } catch {
    // Storage blocked: nothing can remember it fired, so never fire (never loop).
    return true
  }
}

function markFired(): boolean {
  try {
    sessionStorage.setItem(FIRED_KEY, '1')
    return true
  } catch {
    return false
  }
}

/**
 * Sends a user who has not finished first-run setup to `/setup`: in the own workspace, for an active account, and
 * once per tab session, so leaving the wizard by a link is not undone. A reload on `/setup` stays there (the route
 * is kept), and a new tab session asks again.
 */
export function useSetupRedirect(): void {
  const navigate = useNavigate()
  const { pathname } = useLocation()
  const access = useAccess()
  const me = useMe()
  const prefs = usePreferences()
  const ready =
    access.own && me.data?.status === 'active' && prefs.data != null && prefs.data.setup_completed_at == null
  useEffect(() => {
    if (!inFlow(pathname)) takeReturnPath()
  }, [pathname])
  useEffect(() => {
    if (!ready) return
    // Having seen the wizard counts as being sent: leaving it by a link must not pull the user back.
    if (pathname === '/setup') {
      markFired()
      return
    }
    if (exempt(pathname) || alreadyFired() || !markFired()) return
    void navigate('/setup', { replace: true })
  }, [ready, pathname, navigate])
}
