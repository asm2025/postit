import { Fragment, type ReactNode } from 'react'
import type { Ymd } from '@/lib/zone'
import { groupByDay } from './CalendarItem'
import type { DayItem } from './queries'

function weekdayLabel(ymd: Ymd, localeTag: string): string {
  return new Intl.DateTimeFormat(localeTag, { weekday: 'short', timeZone: 'UTC' }).format(new Date(`${ymd}T00:00:00Z`))
}

interface Props {
  days: Ymd[]
  items: DayItem[]
  zone: string
  localeTag: string
  renderDay: (ymd: Ymd, items: DayItem[]) => ReactNode
}

/** The 6-week month grid: weekday headers over seven columns of day cells. */
export function MonthView({ days, items, zone, localeTag, renderDay }: Props) {
  const byDay = groupByDay(items, zone)
  return (
    <div className="relative overflow-x-auto">
      {/* Below this width a day cannot hold a time and its controls, so the grid scrolls sideways instead. */}
      <div className="flex min-w-4xl flex-col gap-1">
        <div className="grid grid-cols-7 gap-1 text-center text-xs font-medium text-muted-foreground">
          {days.slice(0, 7).map((day) => (
            <div key={day}>{weekdayLabel(day, localeTag)}</div>
          ))}
        </div>
        <div className="grid grid-cols-7 gap-1">
          {days.map((day) => (
            <Fragment key={day}>{renderDay(day, byDay.get(day) ?? [])}</Fragment>
          ))}
        </div>
      </div>
    </div>
  )
}
