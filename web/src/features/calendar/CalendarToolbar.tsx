import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { pillClass } from '@/components/kit/pill'
import { Button } from '@/components/ui/button'
import type { Ymd } from '@/lib/zone'
import { periodDays, type CalendarView } from './range'

const VIEWS: CalendarView[] = ['month', 'week', 'agenda']

interface Campaign {
  id: string
  name: string
}

interface Props {
  view: CalendarView
  date: Ymd
  zone: string
  localeTag: string
  weekStart: number
  agendaCount: number
  campaign: string
  campaigns: Campaign[]
  onStep: (step: -1 | 0 | 1) => void
  onView: (view: CalendarView) => void
  onCampaign: (value: string) => void
}

/** The calendar's period title, navigation, view switch, campaign filter, and zone link. */
export function CalendarToolbar({
  view,
  date,
  zone,
  localeTag,
  weekStart,
  agendaCount,
  campaign,
  campaigns,
  onStep,
  onView,
  onCampaign,
}: Props) {
  const { t } = useTranslation('calendar')
  const { first, last } = periodDays(view, date, weekStart, agendaCount)
  const start = new Date(`${first}T00:00:00Z`)
  const end = new Date(`${last}T00:00:00Z`)
  const title =
    view === 'month'
      ? new Intl.DateTimeFormat(localeTag, { month: 'long', year: 'numeric', timeZone: 'UTC' }).format(start)
      : new Intl.DateTimeFormat(localeTag, {
          month: 'short',
          day: 'numeric',
          year: 'numeric',
          timeZone: 'UTC',
        }).formatRange(start, end)

  return (
    <div className="flex flex-wrap items-center gap-3">
      <h2 className="font-display text-xl font-semibold">{title}</h2>
      <div className="flex flex-wrap items-center gap-1.5">
        <Button
          type="button"
          variant="outline"
          size="sm"
          onClick={() => {
            onStep(-1)
          }}
        >
          {t('previous')}
        </Button>
        <Button
          type="button"
          variant="outline"
          size="sm"
          onClick={() => {
            onStep(0)
          }}
        >
          {t('today')}
        </Button>
        <Button
          type="button"
          variant="outline"
          size="sm"
          onClick={() => {
            onStep(1)
          }}
        >
          {t('next')}
        </Button>
      </div>
      <div className="flex flex-wrap items-center gap-1.5" role="group">
        {VIEWS.map((v) => (
          <button
            key={v}
            type="button"
            aria-pressed={view === v}
            className={pillClass(view === v)}
            onClick={() => {
              onView(v)
            }}
          >
            {t(`view.${v}`)}
          </button>
        ))}
      </div>
      <OptionSelect
        aria-label={t('campaign.all')}
        value={campaign}
        anyLabel={t('campaign.all')}
        options={[
          { value: 'none', label: t('campaign.none') },
          ...campaigns.map((c) => ({ value: c.id, label: c.name })),
        ]}
        onChange={onCampaign}
      />
      <Link to="/profile" className="text-sm underline">
        {t('zone', { zone })}
      </Link>
    </div>
  )
}
