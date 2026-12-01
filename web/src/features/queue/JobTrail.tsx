import type { Params } from 'react-router'
import { sectionCrumb } from '@/components/shell/crumbs'
import { TrailView, useCrumbT } from '@/components/shell/TrailBar'
import { isOpen, usePublishJobCached } from './jobQueries'

/**
 * Queue > Job while the job can still change, History > Job once it has ended. The parent follows the job's
 * state, not the page the user came from, so a pasted link gets the same trail. Until the job loads it is the queue's.
 */
export function PublishJobTrail({ params }: { params: Params }) {
  const t = useCrumbT()
  const job = usePublishJobCached(params.id ?? '')
  const ended = job.data !== undefined && !isOpen(job.data.job)
  return <TrailView items={[sectionCrumb(t, ended ? 'history' : 'queue'), { label: t('queue:crumb.job') }]} />
}
