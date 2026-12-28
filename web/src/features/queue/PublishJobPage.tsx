import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Link, useParams } from 'react-router'
import { ApiError, messageFor } from '@/api/errors'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { ErrorText } from '@/components/kit/ErrorText'
import { PageHeader } from '@/components/kit/PageHeader'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { useAllAccounts } from '@/features/accounts/queries'
import { useGranted } from '@/features/delegations/queries'
import { ErrorScreen, Loading } from '@/features/me/StatusScreens'
import { useMe } from '@/features/me/useMe'
import { effectiveZone, useZone } from '@/features/me/timeZones'
import { usePreferences } from '@/features/me/usePreferences'
import { usePlatforms } from '@/features/platforms/queries'
import { useFormat } from '@/i18n/useFormat'
import { useWorkspace } from '@/workspace/context'
import { useAccess } from '@/workspace/useAccess'
import { useCanActOnJob } from '@/workspace/useJobActions'
import { createdByLabel } from './createdBy'
import { cancelSummary } from './deliveryStates'
import { DeliveryRow } from './DeliveryRow'
import { useCancelJob, usePublishJob } from './jobQueries'
import { RescheduleDialog } from './RescheduleDialog'

/** One publish job: when, by whom, and each delivery with what can be done to it. */
export function PublishJobPage() {
  const { t } = useTranslation(['queue', 'common'])
  const id = useParams().id ?? ''
  const { dateTime, zoned } = useFormat()
  const access = useAccess()
  const workspace = useWorkspace()
  const me = useMe()
  const prefs = usePreferences()
  const zone = useZone()
  const platforms = usePlatforms()
  const accounts = useAllAccounts({ includeDisconnected: true })
  const granted = useGranted(1, 100, access.own)
  const job = usePublishJob(id)
  const cancel = useCancelJob(id)
  const canJobActions = useCanActOnJob()
  const [moving, setMoving] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  const [lines, setLines] = useState<string[]>([])
  const [canceling, setCanceling] = useState(false)

  if (!job.data) {
    if (job.isError) {
      const missing = job.error instanceof ApiError && job.error.status === 404
      return (
        <ErrorScreen
          message={missing ? t('queue:job.notFound') : messageFor(job.error)}
          onRetry={() => void job.refetch()}
        />
      )
    }
    return <Loading />
  }
  if (zone === undefined && prefs.isPending) return <Loading />
  const { job: data, etag } = job.data
  const dialogZone = zone ?? effectiveZone(null)
  const when = zone ? zoned(data.scheduled_at, zone) : dateTime(data.scheduled_at)
  const who = createdByLabel(data.created_by, {
    me: me.data?.id ?? null,
    ownerId: workspace.current?.owner.id ?? null,
    ownerName: workspace.current?.owner.display_name ?? null,
    delegates: (granted.data?.data ?? []).map((d) => ({ id: d.delegate.id, name: d.delegate.display_name })),
  })
  const whoText = who.kind === 'you' ? t('queue:job.you') : who.kind === 'named' ? who.name : t('queue:job.someone')

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={t('queue:job.title')}>
        <div className="flex flex-wrap items-center gap-3">
          <Link to={`/compose/${data.post_id}`} className="max-w-md truncate font-medium underline">
            <bdi dir="auto">{data.text_head === '' ? t('queue:noText') : data.text_head}</bdi>
          </Link>
          <Badge variant="outline">{t(`queue:jobStatus.${data.status}`)}</Badge>
          {data.dry_run && <Badge variant="outline">{t('queue:job.test')}</Badge>}
          {data.native_schedule && <Badge variant="outline">{t('queue:job.native')}</Badge>}
        </div>
        <dl className="flex flex-wrap gap-x-6 gap-y-1 text-sm">
          <div className="flex gap-1.5">
            <dt className="text-muted-foreground">{t('queue:job.scheduledFor')}</dt>
            <dd>{when}</dd>
          </div>
          <div className="flex gap-1.5">
            <dt className="text-muted-foreground">{t('queue:job.createdBy')}</dt>
            <dd>
              <bdi dir="auto">{whoText}</bdi>
            </dd>
          </div>
        </dl>
        {canJobActions && (
          <div className="flex flex-wrap gap-2">
            {data.status === 'scheduled' && (
              <Button
                variant="outline"
                onClick={() => {
                  setProblem(null)
                  setMoving(true)
                }}
              >
                {t('queue:reschedule.button')}
              </Button>
            )}
            {(data.status === 'scheduled' || data.status === 'publishing') && (
              <Button
                variant="outline"
                onClick={() => {
                  setCanceling(true)
                }}
              >
                {t('queue:cancel.job.button')}
              </Button>
            )}
          </div>
        )}
      </PageHeader>

      {lines.length > 0 && (
        <ul role="status" className="rounded-xl border border-line bg-raised px-4 py-2 text-sm">
          {lines.map((line) => (
            <li key={line}>{line}</li>
          ))}
        </ul>
      )}

      <section aria-labelledby="deliveries-title" className="flex flex-col gap-3">
        <h2 id="deliveries-title" className="font-display text-lg font-semibold">
          {t('queue:job.deliveries')}
        </h2>
        {data.deliveries.length === 0 ? (
          <p className="text-sm text-muted-foreground">{t('queue:job.noDeliveries')}</p>
        ) : (
          <ul className="flex flex-col gap-3">
            {data.deliveries.map((d) => {
              const account = accounts.data?.find((a) => a.id === d.account_id)
              return (
                <DeliveryRow
                  key={d.id}
                  delivery={d}
                  deliveries={data.deliveries}
                  account={account}
                  platform={account ? platforms.data?.find((p) => p.platform === account.platform) : undefined}
                  zone={zone}
                />
              )
            })}
          </ul>
        )}
      </section>

      <RescheduleDialog
        open={moving}
        onOpenChange={(o) => {
          if (!o) setMoving(false)
        }}
        jobId={id}
        etag={etag}
        zone={dialogZone}
        currentLabel={when}
        onMoved={(outcome) => {
          setMoving(false)
          setLines(outcome.failed.length > 0 ? [t('queue:reschedule.held', { count: outcome.failed.length })] : [])
        }}
      />

      <ConfirmDialog
        open={canceling}
        title={t('queue:cancel.job.title')}
        description={t('queue:cancel.job.body')}
        confirmLabel={t('queue:cancel.job.confirm')}
        destructive
        busy={cancel.isPending}
        onCancel={() => {
          setCanceling(false)
        }}
        onConfirm={() => {
          cancel.mutate(undefined, {
            onSuccess: (report) => {
              setCanceling(false)
              setLines(cancelSummary(report, data.deliveries))
            },
            onError: (e) => {
              setCanceling(false)
              setProblem(messageFor(e))
            },
          })
        }}
      />
      {problem && <ErrorText error={problem} />}
    </div>
  )
}
