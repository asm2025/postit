import type { JobStatus } from './queries'

/** The border-start stripe and badge accent of a job status, from the kit's tokens. */
export const JOB_STATUS_TONE: Record<JobStatus, string> = {
  scheduled: 'border-s-pink-text bg-pink-soft text-pink-text',
  publishing: 'border-s-warn-icon bg-warn-bg text-warn-text',
  published: 'border-s-line bg-raised text-muted-foreground',
  partial: 'border-s-warn-line bg-warn-bg text-warn-text',
  failed: 'border-s-destructive bg-destructive/10 text-destructive',
  canceled: 'border-s-faint bg-raised text-faint',
}

/** The tone classes for one job status. */
export function jobStatusTone(status: JobStatus): string {
  return JOB_STATUS_TONE[status]
}
