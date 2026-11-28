import { keepPreviousData, useQuery } from '@tanstack/react-query'
import { useApi } from '@/api/ApiContext'
import { unwrap } from '@/api/client'
import type { components } from '@/api/schema'
import { useWsKey } from '@/workspace/keys'

export type PublishJobSummary = components['schemas']['PublishJobSummaryDto']
export type JobStatus = components['schemas']['JobStatus']
export type JobPhase = components['schemas']['JobPhaseDto']

/** The statuses a job can have within each phase: what "open" and "finished" mean. */
export const STATUSES_OF: Record<JobPhase, JobStatus[]> = {
  open: ['scheduled', 'publishing'],
  finished: ['published', 'partial', 'failed', 'canceled'],
}

export interface JobFilters {
  phase: JobPhase
  status?: JobStatus
  campaign?: string
  dryRun?: boolean
  /** RFC 3339. */
  from?: string
  to?: string
  post?: string
  page: number
  pageSize: number
}

/**
 * The workspace's publish jobs. The queue lists open jobs, soonest first, and keeps itself fresh every 30 s while
 * the tab is visible; the history lists the rest, newest first.
 */
export function usePublishJobs(f: JobFilters, poll = false) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('publishJobs', 'list', f),
    queryFn: () =>
      unwrap(
        api.GET('/api/v1/publish-jobs', {
          params: {
            query: {
              phase: f.phase,
              status: f.status,
              campaign_id: f.campaign,
              dry_run: f.dryRun,
              from: f.from,
              to: f.to,
              post_id: f.post,
              page: f.page,
              page_size: f.pageSize,
            },
          },
        }),
      ),
    placeholderData: keepPreviousData,
    refetchInterval: poll ? 30_000 : false,
    refetchIntervalInBackground: false,
  })
}
