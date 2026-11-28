import { useTranslation } from 'react-i18next'
import { JobList } from './JobList'

/** What has gone out or stopped, newest first. */
export function HistoryPage() {
  const { t } = useTranslation('queue')
  return <JobList phase="finished" empty={<p className="text-sm text-muted-foreground">{t('history.empty')}</p>} />
}
