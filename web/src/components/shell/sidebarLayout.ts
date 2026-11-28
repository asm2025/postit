import { useCallback, useState, useSyncExternalStore } from 'react'

export const SIDEBAR_PANEL_ID = 'sidebar'
export const CONTENT_PANEL_ID = 'content'
/** The id passed to `useDefaultLayout`; the library prefixes it to build its storage key. */
export const SIDEBAR_LAYOUT_ID = 'postit.sidebar.layout'
/** The key the library writes the docked layout under. */
export const SIDEBAR_LAYOUT_KEY = `react-resizable-panels:${SIDEBAR_LAYOUT_ID}`
export const PINNED_KEY = 'postit.sidebar.pinned'

/** Sidebar width, in percent of the shell (docked) or of the viewport (overlay). */
export const SIDEBAR_DEFAULT = 20
export const SIDEBAR_MIN = 15
export const SIDEBAR_MAX = 90

export function clampPercent(value: number | undefined): number {
  if (value === undefined || Number.isNaN(value)) return SIDEBAR_DEFAULT
  return Math.min(SIDEBAR_MAX, Math.max(SIDEBAR_MIN, value))
}

/**
 * `localStorage` that never throws: blocked site data makes even reading the property throw. The
 * library parses what `getItem` returns without a guard, so a value that is not JSON reads as
 * missing.
 */
export const safeStorage: Pick<Storage, 'getItem' | 'setItem'> = {
  getItem(key) {
    try {
      const value = window.localStorage.getItem(key)
      if (value !== null) JSON.parse(value)
      return value
    } catch {
      return null
    }
  },
  setItem(key, value) {
    try {
      window.localStorage.setItem(key, value)
    } catch {
      // Storage is blocked or full: the choice lasts until reload.
    }
  },
}

/** Whether the sidebar is pinned; defaults to pinned. */
export function useSidebarPinned(): [pinned: boolean, setPinned: (pinned: boolean) => void] {
  const [pinned, setState] = useState(() => safeStorage.getItem(PINNED_KEY) !== 'false')
  const setPinned = useCallback((next: boolean) => {
    setState(next)
    safeStorage.setItem(PINNED_KEY, String(next))
  }, [])
  return [pinned, setPinned]
}

const DESKTOP_QUERY = '(min-width: 48rem)'

function desktopQuery(): MediaQueryList | null {
  return typeof window.matchMedia === 'function' ? window.matchMedia(DESKTOP_QUERY) : null
}

function subscribe(onChange: () => void): () => void {
  const query = desktopQuery()
  query?.addEventListener('change', onChange)
  return () => query?.removeEventListener('change', onChange)
}

/** At least Tailwind's `md` breakpoint; `true` where `matchMedia` is missing (jsdom). */
export function useIsDesktop(): boolean {
  return useSyncExternalStore(subscribe, () => desktopQuery()?.matches ?? true)
}
