import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import type { components } from '@/api/schema'
import { Input } from '@/components/ui/input'

export type ScheduleInputWire = components['schemas']['ScheduleInput']

/** A time to publish at: a wall-clock time in a zone, or an exact instant (once an ambiguous time is resolved). */
export type ScheduleValue = { local: string; zone: string } | { instant: string }

/** `YYYY-MM-DDTHH:MM` gains `:00`; a local time that already has seconds stays as it is. */
function withSeconds(local: string): string {
  return /T\d{2}:\d{2}$/.test(local) ? `${local}:00` : local
}

/** The request's `at`: a local time with its zone, or an RFC 3339 string. */
export function toScheduleInput(value: ScheduleValue): ScheduleInputWire {
  return 'instant' in value ? value.instant : { local: withSeconds(value.local), zone: value.zone }
}

/**
 * The instant for a time that happens twice when the clocks go back, once the user picked an offset
 * (`±HH:MM`, from the violation's `earliest_offset` or `latest_offset`).
 */
export function resolveAmbiguous(local: string, offset: string): ScheduleValue {
  return { instant: `${withSeconds(local)}${offset}` }
}

/** How far `zone` is ahead of UTC at `utcMs`, in ms; 0 for a zone the engine does not know. */
function zoneOffsetMs(zone: string, utcMs: number): number {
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

/**
 * The moment a value stands for, in epoch ms, or null when it is not a complete time. A wall-clock time that
 * does not exist or happens twice gets the offset in force before the change; the server says what is wrong with it.
 */
export function scheduleInstant(value: ScheduleValue | null): number | null {
  if (!value) return null
  if ('instant' in value) {
    const ms = Date.parse(value.instant)
    return Number.isNaN(ms) ? null : ms
  }
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?$/.exec(value.local)
  if (!m) return null
  const seconds = Number(m[6] || 0)
  const asUtc = Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]), Number(m[4]), Number(m[5]), seconds)
  // The offset at the wall-clock time read as UTC is close enough to find the real one.
  return asUtc - zoneOffsetMs(value.zone, asUtc - zoneOffsetMs(value.zone, asUtc))
}

/** `YYYY-MM-DD` of an epoch-ms instant as the wall clock in `zone` shows it. */
function dateIn(ms: number, zone: string): string {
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

/** The wall-clock text of a value, `YYYY-MM-DDTHH:MM:SS`. */
function localOf(value: ScheduleValue | null): string {
  if (!value) return ''
  return 'instant' in value ? value.instant.slice(0, 19) : withSeconds(value.local)
}

interface Props {
  value: ScheduleValue | null
  onChange: (value: ScheduleValue | null) => void
  /** The zone the time is read in (the user's saved zone). */
  zone: string
  /** Earliest instant (epoch ms) the date can start from; the server still refuses a past time. */
  min?: number
  disabled?: boolean
}

/** A date and a time, read in `zone`. Emits `null` until both are filled. */
export function ScheduleInput({ value, onChange, zone, min, disabled }: Props) {
  const { t } = useTranslation('compose')
  const [draft, setDraft] = useState<{ date: string; time: string } | null>(null)
  const local = localOf(value)
  const shown = draft ?? { date: local.slice(0, 10), time: local.slice(11, 16) }

  const update = (next: { date: string; time: string }) => {
    if (next.date !== '' && next.time !== '') {
      setDraft(null)
      onChange({ local: `${next.date}T${next.time}:00`, zone })
    } else {
      setDraft(next)
      onChange(null)
    }
  }

  return (
    <div className="flex flex-wrap items-end gap-3">
      <label className="flex flex-col gap-1 text-sm">
        {t('schedule.date')}
        <Input
          type="date"
          dir="ltr"
          disabled={disabled}
          value={shown.date}
          min={min === undefined ? undefined : dateIn(min, zone)}
          onChange={(e) => {
            update({ ...shown, date: e.target.value })
          }}
        />
      </label>
      <label className="flex flex-col gap-1 text-sm">
        {t('schedule.time')}
        <Input
          type="time"
          dir="ltr"
          disabled={disabled}
          value={shown.time}
          onChange={(e) => {
            update({ ...shown, time: e.target.value })
          }}
        />
      </label>
    </div>
  )
}
