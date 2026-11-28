import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { Panel, PanelTitle } from '@/components/Panel'
import { Button } from '@/components/ui/button'
import { usePreferences } from '@/features/me/usePreferences'
import { usePublishJobs } from '@/features/queue/queries'
import { useFormat } from '@/i18n/useFormat'
import { useAccess } from '@/workspace/useAccess'

/** The next three jobs in the queue, and a way to start a post. */
export function NextUpCard() {
  const { t } = useTranslation('home')
  const { date } = useFormat()
  const canEdit = useAccess().atLeast('edit')
  const zone = usePreferences().data?.timezone
  const jobs = usePublishJobs({ phase: 'open', page: 1, pageSize: 3 })
  return (
    <Panel aria-labelledby="next-h">
      <PanelTitle id="next-h">{t('nextUp.title')}</PanelTitle>
      {jobs.data && jobs.data.data.length === 0 && <p className="text-sm text-muted-foreground">{t('nextUp.empty')}</p>}
      {jobs.data && jobs.data.data.length > 0 && (
        <ul className="flex flex-col gap-2">
          {jobs.data.data.map((j) => (
            <li key={j.id} className="flex flex-col text-sm">
              <Link to={`/publish-jobs/${j.id}`} className="truncate font-medium underline">
                <bdi dir="auto">{j.text_head === '' ? t('nextUp.noText') : j.text_head}</bdi>
              </Link>
              <span className="text-xs text-muted-foreground">
                {date(j.scheduled_at, { dateStyle: 'medium', timeStyle: 'short', ...(zone ? { timeZone: zone } : {}) })}
              </span>
            </li>
          ))}
        </ul>
      )}
      <div className="flex flex-wrap items-center gap-3 text-sm font-semibold">
        {canEdit && (
          <Button asChild>
            <Link to="/compose/new">{t('nextUp.compose')}</Link>
          </Button>
        )}
        <Link to="/queue" className="no-underline">
          {t('nextUp.queue')}
        </Link>
      </div>
    </Panel>
  )
}
