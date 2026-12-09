const KEY = 'postit.returnPath'

/** The one internal path a flow may come back to: nothing a stored value says can send the user anywhere else. */
const ALLOWED = '/setup'

/** Remembers where the connect and add-provider flows go back to; kept in the tab so it survives the OAuth round trip. */
export function setReturnPath(path: string): void {
  if (path !== ALLOWED) return
  try {
    sessionStorage.setItem(KEY, path)
  } catch {
    // Storage blocked: the flow ends where it does without setup.
  }
}

/** Reads and clears the stored path; anything other than `/setup` reads as `null`. */
export function takeReturnPath(): string | null {
  try {
    const value = sessionStorage.getItem(KEY)
    sessionStorage.removeItem(KEY)
    return value === ALLOWED ? value : null
  } catch {
    return null
  }
}
