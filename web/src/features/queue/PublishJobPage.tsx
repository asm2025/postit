import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Link, useParams } from 'react-router'
import { ApiError, messageFor } from '@/api/errors'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { ErrorText } from '@/components/kit/ErrorText'
import { PageHeader } from '@/components/kit/PageHeader'
import { ScheduleInput, resolveAmbiguous, toScheduleInput, type ScheduleValue } from '@/components/kit/ScheduleInput'
import { ViolationList, type Violation } from '@/components/kit/ViolationList'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog'
import { useAllAccounts } from '@/features/accounts/queries'
import { useGranted } from '@/features/delegations/queries'
import { ErrorScreen, Loading } from '@/features/me/StatusScreens'
import { useMe } from '@/features/me/useMe'
import { usePreferences } from '@/features/me/usePreferences'
import { usePlatforms } from '@/features/platforms/queries'
import { useFormat } from '@/i18n/useFormat'
import { useClock } from '@/lib/clock'
import { useWorkspace } from '@/workspace/context'
import { useAccess } from '@/workspace/useAccess'
import { createdByLabel } from './createdBy'
import { cancelSummary } from './deliveryStates'
import { DeliveryRow } from './DeliveryRow'
import { useCancelJob, usePublishJob, useRescheduleJob } from './jobQueries'

/** One publish job: when, by whom, and each delivery with what can be done to it. */
export function PublishJobPage() {
  const { t } = useTranslation(['queue', 'common'])
  const id = useParams().id ?? ''
  const { dateTime, date } = useFormat()
  const clock = useClock()
  const access = useAccess()
  const canAct = access.atLeast('publish')
  const workspace = useWorkspace()
  const me = useMe()
  const prefs = usePreferences()
  const platforms = usePlatforms()
  const accounts = useAllAccounts({ includeDisconnected: true })
  const granted = useGranted(1, 100, access.own)
  const job = usePublishJob(id)
  const reschedule = useRescheduleJob(id)
  const cancel = useCancelJob(id)
  const [moving, setMoving] = useState(false)
  const [at, setAt] = useState<ScheduleValue | null>(null)
  const [problem, setProblem] = useState<{ violations?: Violation[]; message?: string } | null>(null)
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
  const { job: data, etag } = job.data
  const zone = prefs.data?.timezone
  const when = zone
    ? date(data.scheduled_at, { dateStyle: 'medium', timeStyle: 'short', timeZone: zone })
    : dateTime(data.scheduled_at)
  const who = createdByLabel(data.created_by, {
    me: me.data?.id ?? null,
    ownerId: workspace.current?.owner.id ?? null,
    ownerName: workspace.current?.owner.display_name ?? null,
    delegates: (granted.data?.data ?? []).map((d) => ({ id: d.delegate.id, name: d.delegate.display_name })),
  })
  const whoText = who.kind === 'you' ? t('queue:job.you') : who.kind === 'named' ? who.name : t('queue:job.someone')
  // A job is acted on as a whole, and the server shows a limited delegate only its own deliveries of it: they
  // cannot tell whether the rest is theirs, so whole-job actions are for people who reach every account.
  const canJobActions = canAct && (access.own || workspace.current?.all_accounts === true)

  const ambiguous = (problem?.violations ?? []).filter((v) => v.code === 'schedule_time_ambiguous')
  const move = (value: ScheduleValue) => {
    setProblem(null)
    reschedule.mutate(
      { etag, at: toScheduleInput(value) },
      {
        onSuccess: (outcome) => {
          setMoving(false)
          setLines(outcome.failed.length > 0 ? [t('queue:reschedule.held', { count: outcome.failed.length })] : [])
        },
        onError: (e) => {
          if (e instanceof ApiError && e.code === 'validation_failed' && e.violations.length > 0) {
            setProblem({ violations: e.violations as Violation[] })
          } else {
            setProblem({ message: messageFor(e) })
          }
        },
      },
    )
  }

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

      <Dialog
        open={moving}
        onOpenChange={(o) => {
          if (!o) setMoving(false)
        }}
      >
        <DialogContent>
          <DialogHeader>
            <DialogTitle>{t('queue:reschedule.title')}</DialogTitle>
            <DialogDescription>{when}</DialogDescription>
          </DialogHeader>
          <ScheduleInput value={at} onChange={setAt} zone={zone ?? 'UTC'} min={clock.now()} />
          {ambiguous.map((v, i) => {
            const params = (v.params ?? {}) as Record<string, string>
            return (
              <div
                key={i}
                role="group"
                aria-label={t('queue:reschedule.ambiguous')}
                className="flex flex-wrap items-center gap-2"
              >
                <span className="text-sm">{t('queue:reschedule.ambiguous')}</span>
                {[params.earliest_offset, params.latest_offset].map((offset) => (
                  <Button
                    key={offset}
                    size="sm"
                    variant="outline"
                    onClick={() => {
                      const picked = resolveAmbiguous(params.local, offset)
                      setAt(picked)
                      move(picked)
                    }}
                  >
                    {offset}
                  </Button>
                ))}
              </div>
            )
          })}
          {problem?.violations && <ViolationList violations={problem.violations} accounts={accounts.data ?? []} />}
          <ErrorText error={problem?.message ?? null} />
          <DialogFooter>
            <Button
              variant="outline"
              onClick={() => {
                setMoving(false)
              }}
            >
              {t('common:actions.cancel')}
            </Button>
            <Button
              disabled={at === null || reschedule.isPending}
              onClick={() => {
                if (at) move(at)
              }}
            >
              {t('queue:reschedule.confirm')}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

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
              setProblem({ message: messageFor(e) })
            },
          })
        }}
      />
      {!moving && problem?.message && <ErrorText error={problem.message} />}
    </div>
  )
}
