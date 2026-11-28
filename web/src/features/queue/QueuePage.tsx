import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { Button } from '@/components/ui/button'
import { useAccess } from '@/workspace/useAccess'
import { JobList } from './JobList'

/** What is waiting to go out or going out now, soonest first. */
export function QueuePage() {
  const { t } = useTranslation('queue')
  const canEdit = useAccess().atLeast('edit')
  return (
    <JobList
      phase="open"
      empty={
        <div className="flex flex-col items-start gap-3">
          <p className="text-sm text-muted-foreground">{t('queue.empty')}</p>
          {canEdit && (
            <Button asChild>
              <Link to="/compose/new">{t('queue.compose')}</Link>
            </Button>
          )}
        </div>
      }
    />
  )
}
