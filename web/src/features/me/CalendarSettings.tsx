import { useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { ErrorText } from '@/components/kit/ErrorText'
import { FormField } from '@/components/kit/FormField'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { Checkbox } from '@/components/ui/checkbox'
import { currentLocale } from '@/i18n'
import { formatLocale } from '@/i18n/locales'
import { usePreferences, useUpdatePreferences } from './usePreferences'
import { automaticWeek, dayIndex, weekdayAt, weekdayName, WEEKDAYS, type Weekday } from './week'

/** The user's own calendar week: the first day and the work days, automatic until chosen. */
export function CalendarSettings() {
  const { t } = useTranslation('me')
  const prefs = usePreferences()
  const update = useUpdatePreferences()
  const [choosing, setChoosing] = useState(false)
  const [draft, setDraft] = useState<Weekday[] | null>(null)
  const toggle = useRef(0)
  if (prefs.isError) return <ErrorText error={prefs.error} />
  const data = prefs.data
  if (!data) return null

  const localeTag = formatLocale(currentLocale())
  const autoWeek = automaticWeek(window.navigator.language)
  const describeDays = (indices: readonly number[]): string => {
    if (indices.length === 5 && [1, 2, 3, 4, 5].every((day) => indices.includes(day))) {
      return t('calendar.workDays.range', {
        from: weekdayName('monday', localeTag),
        to: weekdayName('friday', localeTag),
      })
    }
    return indices.map((index) => weekdayName(weekdayAt(index), localeTag)).join(', ')
  }
  const firstDayOptions = [
    {
      value: 'auto',
      label: t('calendar.firstDay.auto', { day: weekdayName(weekdayAt(autoWeek.firstDay), localeTag) }),
    },
    ...WEEKDAYS.map((day) => ({ value: day, label: weekdayName(day, localeTag) })),
  ]
  const workDaysOptions = [
    { value: 'auto', label: t('calendar.workDays.auto', { days: describeDays(autoWeek.workDays) }) },
    { value: 'choose', label: t('calendar.workDays.choose') },
  ]
  const savedDays = data.work_days ?? null
  const shownDays = draft ?? savedDays
  const showDays = shownDays !== null || choosing
  const workDays = (shownDays !== null ? shownDays.map(dayIndex) : autoWeek.workDays).sort((a, b) => a - b)
  const toggleDay = (day: Weekday, on: boolean) => {
    const next = new Set(workDays)
    if (on) next.add(dayIndex(day))
    else next.delete(dayIndex(day))
    const indices = [...next].sort((a, b) => a - b)
    const nextDays = WEEKDAYS.filter((d) => indices.includes(dayIndex(d)))
    const mine = ++toggle.current
    setDraft(nextDays)
    update.mutate(
      { work_days: nextDays },
      {
        onError: () => {
          if (mine === toggle.current) setDraft(null)
        },
      },
    )
  }
  const chooseAutomatic = () => {
    const wasShown = shownDays !== null
    toggle.current += 1
    setChoosing(false)
    setDraft(null)
    if (wasShown) update.mutate({ work_days: null })
  }

  return (
    <section aria-labelledby="calendar-settings-title" className="flex flex-col gap-5">
      <div className="flex flex-col gap-1">
        <h2 id="calendar-settings-title" className="font-display text-xl font-semibold">
          {t('calendar.title')}
        </h2>
        <p className="text-sm text-muted-foreground">{t('calendar.hint')}</p>
      </div>
      <FormField label={t('calendar.firstDay.label')}>
        <OptionSelect
          aria-label={t('calendar.firstDay.label')}
          value={data.week_starts_on ?? 'auto'}
          options={firstDayOptions}
          onChange={(value) => {
            update.mutate({ week_starts_on: value === 'auto' ? null : (value as Weekday) })
          }}
        />
      </FormField>
      <FormField label={t('calendar.workDays.label')}>
        <OptionSelect
          aria-label={t('calendar.workDays.label')}
          value={showDays ? 'choose' : 'auto'}
          options={workDaysOptions}
          onChange={(value) => {
            if (value === 'choose') {
              setChoosing(true)
              return
            }
            chooseAutomatic()
          }}
        />
      </FormField>
      {showDays && (
        <div className="flex flex-wrap gap-x-4 gap-y-2">
          {WEEKDAYS.map((day) => {
            const checked = workDays.includes(dayIndex(day))
            return (
              <label key={day} className="flex items-center gap-2 text-sm">
                <Checkbox
                  checked={checked}
                  disabled={checked && workDays.length === 1}
                  onCheckedChange={(on) => {
                    toggleDay(day, on === true)
                  }}
                />
                {weekdayName(day, localeTag)}
              </label>
            )
          })}
        </div>
      )}
      <ErrorText error={update.error} />
    </section>
  )
}
