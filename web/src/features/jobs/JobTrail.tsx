import type { Params } from 'react-router'
import { sectionCrumb } from '@/components/shell/crumbs'
import { TrailView, useCrumbT } from '@/components/shell/TrailBar'
import { useJobCached } from './queries'

/** Jobs > the job's type. While the job loads the item reads "Job"; when it is gone, only Jobs shows. */
export function JobTrail({ params }: { params: Params }) {
  const t = useCrumbT()
  const job = useJobCached(params.id ?? '')
  const section = sectionCrumb(t, 'jobs')
  if (job.isError) return <TrailView items={[section]} />
  return (
    <TrailView
      items={[
        section,
        job.data
          ? { label: <bdi dir="ltr">{job.data.job.job_type}</bdi>, title: job.data.job.job_type }
          : { label: t('jobs:crumb.job') },
      ]}
    />
  )
}
