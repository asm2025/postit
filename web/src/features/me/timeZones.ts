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

export function browserZone(): string | null {
  try {
    return new Intl.DateTimeFormat().resolvedOptions().timeZone || null
  } catch {
    return null
  }
}
