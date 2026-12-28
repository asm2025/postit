import { Fragment, type ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { Button } from '@/components/ui/button'
import type { Ymd } from '@/lib/zone'
import { groupByDay } from './CalendarItem'
import type { DayItem } from './queries'

interface Props {
  days: Ymd[]
  items: DayItem[]
  zone: string
  renderDay: (ymd: Ymd, items: DayItem[]) => ReactNode
  onShowMore: () => void
}

/** The loaded agenda span, one section per day, then Show more for the next 30 days. */
export function AgendaView({ days, items, zone, renderDay, onShowMore }: Props) {
  const { t } = useTranslation('calendar')
  const byDay = groupByDay(items, zone)
  return (
    <div className="flex flex-col gap-2">
      {days.map((day) => (
        <Fragment key={day}>{renderDay(day, byDay.get(day) ?? [])}</Fragment>
      ))}
      <div>
        <Button type="button" variant="outline" onClick={onShowMore}>
          {t('showMore')}
        </Button>
      </div>
    </div>
  )
}
