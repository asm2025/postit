import { usePreferences } from './usePreferences'

export const DEFAULT_ZONE = 'UTC'
/** Every IANA zone the browser knows, plus the ones in use (an engine's list may leave out UTC). */
export function zoneOptions(...extra: string[]): { value: string; label: string; dir: 'ltr' }[] {
  let known: string[] = []
  try {
    // Older Safari and Firefox lack it: the zones in use are then the whole list.
    known = Intl.supportedValuesOf('timeZone')
  } catch {
    /* keep the fallback */
  }
  const all = new Set<string>([DEFAULT_ZONE, ...known, ...extra])
  return [...all].sort().map((z) => ({ value: z, label: z, dir: 'ltr' }))
}

/** The browser's zone, or null when it names none or one that cannot format times (Chromium's `Etc/Unknown`). */
export function browserZone(): string | null {
  try {
    const zone = new Intl.DateTimeFormat().resolvedOptions().timeZone
    if (!zone) return null
    new Intl.DateTimeFormat('en-US', { timeZone: zone })
    return zone
  } catch {
    return null
  }
}

/** The saved zone, else the browser's, else UTC. A saved UTC is a choice and is kept. */
export function effectiveZone(saved: string | null, browser?: string | null): string {
  if (saved != null) return saved
  const detected = browser === undefined ? browserZone() : browser
  return detected != null && detected !== '' ? detected : DEFAULT_ZONE
}

/** The zone in force for the signed-in user, or undefined until their preferences load. */
export function useZone(): string | undefined {
  const prefs = usePreferences()
  if (!prefs.data) return undefined
  return effectiveZone(prefs.data.timezone ?? null)
}
