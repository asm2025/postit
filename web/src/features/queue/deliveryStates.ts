import i18next from 'i18next'
import type { components } from '@/api/schema'

export type Delivery = components['schemas']['DeliveryDto']
export type DeliveryState = components['schemas']['DeliveryStateDto']
export type CancelReport = components['schemas']['CancelReportDto']

/** A delivery with nothing left to happen to it: it is not worth polling for. */
export const TERMINAL: readonly DeliveryState[] = ['published', 'failed', 'dead_letter', 'canceled', 'simulated']

export interface Actions {
  cancel: boolean
  retry: boolean
  /** A photo would be sent as a smaller copy: the user can agree while it waits for its time or for that answer. */
  agree: boolean
  resolve: boolean
  /** The post may already be live: a retry then needs a second, explicit tick. */
  acknowledgeUnknown: boolean
}

/**
 * What a user can do to a delivery in this state (plan 03, "Rescheduling, canceling, and retrying"): cancel while it
 * has not finished (never while its outcome is unknown: resolve that instead), retry a failure, and mark by hand a
 * delivery whose outcome nobody knows.
 */
export function actionsFor(
  d: Pick<Delivery, 'state' | 'parked_reason'> & { smaller_copies?: readonly unknown[] },
): Actions {
  const unresolvable = d.state === 'parked' && d.parked_reason === 'outcome_unresolvable'
  const smallerCopyParked = d.state === 'parked' && d.parked_reason === 'smaller_copy_not_agreed'
  return {
    cancel: ['pending', 'parked', 'claimed', 'in_flight', 'processing'].includes(d.state),
    retry: ['dead_letter', 'failed', 'parked', 'outcome_unknown'].includes(d.state) && !smallerCopyParked,
    agree: smallerCopyParked || (d.state === 'pending' && (d.smaller_copies?.length ?? 0) > 0),
    resolve: d.state === 'outcome_unknown' || unresolvable || d.state === 'dead_letter',
    acknowledgeUnknown: d.state === 'outcome_unknown' || unresolvable,
  }
}

const translate = i18next.t.bind(i18next) as (key: string, options?: Record<string, unknown>) => string

/**
 * What a cancel report says, line by line: how many were canceled, how many stop at their next safe point (and may
 * still go out), and for each that could not be canceled, why. The same words serve a job and a single delivery.
 */
export function cancelSummary(report: CancelReport, deliveries: readonly Delivery[]): string[] {
  const lines: string[] = []
  if (report.canceled.length > 0) lines.push(translate('queue:cancel.canceled', { count: report.canceled.length }))
  if (report.requested.length > 0) lines.push(translate('queue:cancel.requested', { count: report.requested.length }))
  for (const id of report.not_cancelable) {
    const d = deliveries.find((x) => x.id === id)
    const reason =
      d?.state === 'outcome_unknown'
        ? 'unknown'
        : d?.state === 'processing' && d.remote_publish_at
          ? 'held'
          : d?.state === 'processing'
            ? 'processing'
            : 'finished'
    lines.push(translate(`queue:cancel.not.${reason}`))
  }
  return lines
}
