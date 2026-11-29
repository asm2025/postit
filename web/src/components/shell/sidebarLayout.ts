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

/** `localStorage.getItem` that never throws: blocked site data makes even reading the property throw. */
function readStorage(key: string): string | null {
  try {
    return window.localStorage.getItem(key)
  } catch {
    return null
  }
}

function writeStorage(key: string, value: string): void {
  try {
    window.localStorage.setItem(key, value)
  } catch {
    // Storage is blocked or full: the choice lasts until reload.
  }
}

/** A saved layout the library can read: a non-empty JSON object of finite numbers. */
function isLayout(value: string): boolean {
  try {
    const layout: unknown = JSON.parse(value)
    if (typeof layout !== 'object' || layout === null || Array.isArray(layout)) return false
    const sizes = Object.values(layout)
    return sizes.length > 0 && sizes.every((size) => typeof size === 'number' && Number.isFinite(size))
  } catch {
    return false
  }
}

/**
 * Layout storage for the library that never throws. The library parses what `getItem` returns
 * without a guard and reads it as a map of sizes, so anything else reads as missing.
 */
export const safeStorage: Pick<Storage, 'getItem' | 'setItem'> = {
  getItem(key) {
    const value = readStorage(key)
    return value !== null && isLayout(value) ? value : null
  },
  setItem: writeStorage,
}

/** Whether the sidebar is pinned; defaults to pinned. */
export function useSidebarPinned(): [pinned: boolean, setPinned: (pinned: boolean) => void] {
  const [pinned, setState] = useState(() => readStorage(PINNED_KEY) !== 'false')
  const setPinned = useCallback((next: boolean) => {
    setState(next)
    writeStorage(PINNED_KEY, String(next))
  }, [])
  return [pinned, setPinned]
}

export const COLLAPSED_KEY = 'postit.sidebar.collapsed'

/** The collapsed sections' ids, as saved: a JSON array of strings, anything else reads as none. */
function readCollapsed(): readonly string[] {
  try {
    const saved: unknown = JSON.parse(readStorage(COLLAPSED_KEY) ?? '[]')
    return Array.isArray(saved) ? saved.filter((id): id is string => typeof id === 'string') : []
  } catch {
    return []
  }
}

// One store for every sidebar on the page (the docked one and the overlay), so they agree.
let collapsed: readonly string[] | null = null
const collapsedListeners = new Set<() => void>()

function collapsedSnapshot(): readonly string[] {
  collapsed ??= readCollapsed()
  return collapsed
}

function notifyCollapsed(): void {
  collapsedListeners.forEach((listener) => {
    listener()
  })
}

/** Another tab folded or unfolded a section: follow it. */
function onStorage(event: StorageEvent): void {
  if (event.key !== COLLAPSED_KEY && event.key !== null) return
  collapsed = readCollapsed()
  notifyCollapsed()
}

function subscribeCollapsed(onChange: () => void): () => void {
  if (collapsedListeners.size === 0) window.addEventListener('storage', onStorage)
  collapsedListeners.add(onChange)
  return () => {
    collapsedListeners.delete(onChange)
    if (collapsedListeners.size === 0) window.removeEventListener('storage', onStorage)
  }
}

/** Forgets the cached sections, so the next read comes from storage (tests clear storage). */
export function resetCollapsedSections(): void {
  collapsed = null
}

/** Whether a sidebar section is collapsed, remembered across reloads; sections start expanded. */
export function useSectionCollapsed(id: string): [collapsed: boolean, toggle: () => void] {
  const ids = useSyncExternalStore(subscribeCollapsed, collapsedSnapshot)
  const toggle = useCallback(() => {
    const current = collapsedSnapshot()
    collapsed = current.includes(id) ? current.filter((s) => s !== id) : [...current, id]
    writeStorage(COLLAPSED_KEY, JSON.stringify(collapsed))
    notifyCollapsed()
  }, [id])
  return [ids.includes(id), toggle]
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
