/** A calendar day, `YYYY-MM-DD`. */
export type Ymd = string

/** How far `zone` is ahead of UTC at `utcMs`, in ms; 0 for a zone the engine does not know. */
export function zoneOffsetMs(zone: string, utcMs: number): number {
  try {
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone: zone,
      hourCycle: 'h23',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      second: '2-digit',
    }).formatToParts(new Date(utcMs))
    const n = (type: string) => Number(parts.find((p) => p.type === type)?.value ?? 0)
    const asUtc = Date.UTC(n('year'), n('month') - 1, n('day'), n('hour'), n('minute'), n('second'))
    return asUtc - Math.floor(utcMs / 1000) * 1000
  } catch {
    return 0
  }
}

/** `YYYY-MM-DD` of an epoch-ms instant as the wall clock in `zone` shows it. */
export function dateIn(ms: number, zone: string): Ymd {
  try {
    const parts = new Intl.DateTimeFormat('en-CA', {
      timeZone: zone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
    }).formatToParts(new Date(ms))
    const part = (type: string) => parts.find((p) => p.type === type)?.value ?? ''
    return `${part('year')}-${part('month')}-${part('day')}`
  } catch {
    return new Date(ms).toISOString().slice(0, 10)
  }
}

/** The wall-clock time of an epoch-ms instant in `zone`, `HH:MM:SS`. */
export function timeIn(ms: number, zone: string): string {
  try {
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone: zone,
      hourCycle: 'h23',
      hour: '2-digit',
      minute: '2-digit',
      second: '2-digit',
    }).formatToParts(new Date(ms))
    const part = (type: string) => parts.find((p) => p.type === type)?.value ?? ''
    return `${part('hour')}:${part('minute')}:${part('second')}`
  } catch {
    return new Date(ms).toISOString().slice(11, 19)
  }
}

/** Pure calendar arithmetic on a day, with no zone. */
export function addDays(ymd: Ymd, n: number): Ymd {
  const [y, m, d] = ymd.split('-').map(Number)
  return new Date(Date.UTC(y, m - 1, d + n)).toISOString().slice(0, 10)
}

/** Whether a text is a day that exists, as `YYYY-MM-DD` in the years 1000 to 2999. */
export function isYmd(raw: string): boolean {
  return /^[12]\d{3}-\d{2}-\d{2}$/.test(raw) && addDays(raw, 0) === raw
}

/** The weekday of a day, where 0 is Sunday. */
export function weekdayOf(ymd: Ymd): number {
  const [y, m, d] = ymd.split('-').map(Number)
  return new Date(Date.UTC(y, m - 1, d)).getUTCDay()
}

/**
 * The epoch ms of local midnight at the start of `ymd` in `zone`. When midnight does not exist,
 * it is the first instant of that day.
 */
export function startOfDay(ymd: Ymd, zone: string): number {
  const [y, m, d] = ymd.split('-').map(Number)
  const asUtc = Date.UTC(y, m - 1, d)
  // The offset at the wall-clock time read as UTC is close enough to find the real one.
  const ms = asUtc - zoneOffsetMs(zone, asUtc - zoneOffsetMs(zone, asUtc))
  if (dateIn(ms, zone) === ymd) return ms
  // Midnight was skipped (a DST change at 00:00): step to the first instant of the day.
  const limit = asUtc + 36 * 60 * 60 * 1000
  let t = ms
  while (dateIn(t, zone) !== ymd && t < limit) t += 60_000
  while (t - 1000 >= ms && dateIn(t - 1000, zone) === ymd) t -= 1000
  return t
}

/** The same wall-clock time on `target`, in `zone`, as the server's schedule input. */
export function moveToDay(scheduledAt: string, zone: string, target: Ymd): { local: string; zone: string } {
  return { local: `${target}T${timeIn(Date.parse(scheduledAt), zone)}`, zone }
}
