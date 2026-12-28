import { ChevronLeft, ChevronRight } from 'lucide-react'
import { useTranslation } from 'react-i18next'
import { cn } from 'cn'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { Button } from '@/components/ui/button'
import type { Week } from '@/features/me/week'
import type { Ymd } from '@/lib/zone'
import { periodDays, viewDays, type CalendarView } from './range'

const VIEWS: readonly CalendarView[] = ['month', 'week', 'workweek', 'agenda']

interface Campaign {
  id: string
  name: string
}

interface Props {
  view: CalendarView
  date: Ymd
  today: Ymd
  localeTag: string
  week: Week
  campaign: string
  campaigns: Campaign[]
  onStep: (step: -1 | 0 | 1) => void
  onView: (view: CalendarView) => void
  onCampaign: (value: string) => void
}

/** Whether the Today button would do nothing: today is already in the period the view shows. */
function todayInPeriod(view: CalendarView, date: Ymd, week: Week, today: Ymd): boolean {
  if (view === 'workweek') return viewDays('workweek', date, week.firstDay).includes(today)
  const { first, last } = periodDays(view, date, week)
  return today >= first && today <= last
}

/** The calendar's period title, navigation, campaign filter, and four views. */
export function CalendarToolbar({
  view,
  date,
  today,
  localeTag,
  week,
  campaign,
  campaigns,
  onStep,
  onView,
  onCampaign,
}: Props) {
  const { t } = useTranslation('calendar')
  const { first, last } = periodDays(view, date, week)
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
  const todayDisabled = todayInPeriod(view, date, week, today)
  const previousLabel = t(`previous.${view}`)
  const nextLabel = t(`next.${view}`)

  return (
    <div className="postit-calendar-toolbar">
      <div className="postit-calendar-toolbar-grid">
        <button
          type="button"
          disabled={todayDisabled}
          onClick={() => {
            onStep(0)
          }}
          className="postit-calendar-today inline-flex min-h-11 shrink-0 items-center justify-center rounded-lg border border-transparent bg-pink-soft px-3.5 text-sm font-medium text-ink hover:bg-raised focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:outline-none disabled:pointer-events-none disabled:bg-raised disabled:text-muted-foreground"
        >
          {t('today')}
        </button>

        <div className="postit-calendar-filter w-44 min-w-0 shrink-0">
          <OptionSelect
            fill
            aria-label={t('campaign.all')}
            value={campaign}
            anyLabel={t('campaign.all')}
            options={[
              { value: 'none', label: t('campaign.none') },
              ...campaigns.map((c) => ({ value: c.id, label: c.name })),
            ]}
            onChange={onCampaign}
          />
        </div>

        <div className="postit-calendar-nav flex min-w-0 items-center gap-2">
          <Button
            type="button"
            variant="outline"
            size="icon"
            className="rounded-full"
            aria-label={previousLabel}
            title={previousLabel}
            onClick={() => {
              onStep(-1)
            }}
          >
            <ChevronLeft aria-hidden="true" className="rtl:rotate-180" />
          </Button>
          <Button
            type="button"
            variant="outline"
            size="icon"
            className="rounded-full"
            aria-label={nextLabel}
            title={nextLabel}
            onClick={() => {
              onStep(1)
            }}
          >
            <ChevronRight aria-hidden="true" className="rtl:rotate-180" />
          </Button>
          <h2 className="min-w-0 flex-1 truncate font-display text-xl font-semibold">{title}</h2>
        </div>

        <div role="group" className="postit-calendar-views">
          {VIEWS.map((v) => (
            <button
              key={v}
              type="button"
              aria-pressed={view === v}
              className={cn(
                'postit-calendar-view inline-flex min-h-11 items-center justify-center rounded-md px-2.5 text-sm font-medium focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:outline-none',
                view === v ? 'bg-pink text-on-pink' : 'bg-transparent text-ink hover:bg-raised',
              )}
              onClick={() => {
                onView(v)
              }}
            >
              {t(`view.${v}`)}
            </button>
          ))}
        </div>
      </div>
    </div>
  )
}
