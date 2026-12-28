import { useMemo, type ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { DateRangeFilter } from '@/components/kit/DateRangeFilter'
import { DataTable } from '@/components/kit/DataTable'
import { ErrorText } from '@/components/kit/ErrorText'
import { FormField } from '@/components/kit/FormField'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { PageHeader } from '@/components/kit/PageHeader'
import { PlatformBadge } from '@/components/kit/PlatformBadge'
import { scheduleInstant } from '@/components/kit/ScheduleInput'
import { columnHelper } from '@/components/kit/tableColumns'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { useAllAccounts } from '@/features/accounts/queries'
import { CampaignSelect } from '@/features/campaigns/CampaignSelect'
import { useCampaigns } from '@/features/campaigns/queries'
import { usePreferences } from '@/features/me/usePreferences'
import { usePlatforms } from '@/features/platforms/queries'
import { useFormat } from '@/i18n/useFormat'
import { useListParams } from '@/lib/listParams'
import { usePublishJobs, STATUSES_OF, type JobPhase, type JobStatus, type PublishJobSummary } from './queries'
import { jobStatusTone } from './statusTone'

/** A filter's wall-clock time as an instant, read in the zone the list shows times in (the browser's without one). */
function iso(local: string, zone: string | undefined): string | undefined {
  if (!local) return undefined
  const ms = zone ? scheduleInstant({ local, zone }) : new Date(local).getTime()
  return ms === null || Number.isNaN(ms) ? undefined : new Date(ms).toISOString()
}

/**
 * A list of publish jobs for one phase: the queue (open jobs, refreshed while visible) or the history (finished
 * ones). Filters, paging, and the one-post chip all live in the URL.
 */
export function JobList({ phase, empty }: { phase: JobPhase; empty: ReactNode }) {
  const { t } = useTranslation(['queue', 'common', 'campaigns'])
  const { dateTime, zoned } = useFormat()
  const list = useListParams()
  const prefs = usePreferences()
  const platforms = usePlatforms()
  const accounts = useAllAccounts({ includeDisconnected: true })
  const campaigns = useCampaigns({ includeArchived: true, page: 1, pageSize: 100 })

  const status = list.get('status') as JobStatus | ''
  const tests = list.get('tests')
  const post = list.get('post')
  const from = list.get('from')
  const to = list.get('to')
  const zone = prefs.data?.timezone ?? undefined
  const jobs = usePublishJobs(
    {
      phase,
      status: STATUSES_OF[phase].includes(status as JobStatus) ? (status as JobStatus) : undefined,
      campaign: list.get('campaign') || undefined,
      dryRun: tests === 'only' ? true : tests === 'none' ? false : undefined,
      from: iso(from, zone),
      to: iso(to, zone),
      post: post || undefined,
      page: list.page,
      pageSize: list.pageSize,
    },
    phase === 'open',
  )

  const campaignOf = useMemo(() => new Map((campaigns.data?.data ?? []).map((c) => [c.id, c])), [campaigns.data])

  const columns = useMemo(() => {
    const col = columnHelper<PublishJobSummary>()
    return col.columns([
      col.display({
        id: 'post',
        header: t('queue:col.post'),
        meta: { className: 'max-w-md whitespace-normal' },
        cell: ({ row: { original: j } }) => (
          <span className="flex flex-wrap items-center gap-2">
            <Link to={`/publish-jobs/${j.id}`} className="block max-w-xs truncate font-medium underline">
              <bdi dir="auto">{j.text_head === '' ? t('queue:noText') : j.text_head}</bdi>
            </Link>
            {j.dry_run && <Badge variant="outline">{t('queue:testRun')}</Badge>}
          </span>
        ),
      }),
      col.display({
        id: 'accounts',
        header: t('queue:col.accounts'),
        meta: { className: 'whitespace-normal' },
        cell: ({ row: { original: j } }) => (
          <span className="flex flex-wrap gap-1.5">
            {j.account_ids.map((id) => {
              const account = accounts.data?.find((a) => a.id === id)
              const platform = account ? platforms.data?.find((p) => p.platform === account.platform) : undefined
              return (
                <span key={id} title={account?.display_name} className="inline-flex">
                  {platform ? <PlatformBadge platform={platform} size="sm" showName={false} /> : null}
                  <span className="sr-only">{account?.display_name ?? id}</span>
                </span>
              )
            })}
          </span>
        ),
      }),
      col.display({
        id: 'when',
        header: t('queue:col.when'),
        cell: ({ row: { original: j } }) => (zone ? zoned(j.scheduled_at, zone) : dateTime(j.scheduled_at)),
      }),
      col.display({
        id: 'status',
        header: t('queue:col.status'),
        cell: ({ row: { original: j } }) => (
          <Badge variant="outline" className={jobStatusTone(j.status)}>
            {t(`queue:jobStatus.${j.status}`)}
          </Badge>
        ),
      }),
      col.display({
        id: 'campaign',
        header: t('queue:col.campaign'),
        cell: ({ row: { original: j } }) => {
          const c = j.campaign_id ? campaignOf.get(j.campaign_id) : undefined
          if (!c) return null
          return (
            <span className="flex items-center gap-1.5">
              {c.color && (
                <span
                  aria-hidden="true"
                  className="inline-block size-3 rounded-full"
                  style={{ backgroundColor: c.color }}
                />
              )}
              <bdi dir="auto">{c.name}</bdi>
            </span>
          )
        },
      }),
    ])
  }, [t, dateTime, zoned, zone, accounts.data, platforms.data, campaignOf])

  const title = t(`queue:${phase === 'open' ? 'queue' : 'history'}.title`)
  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={title}>
        <p className="text-sm text-muted-foreground">{t(`queue:${phase === 'open' ? 'queue' : 'history'}.intro`)}</p>
      </PageHeader>
      <div className="flex flex-wrap items-end gap-2">
        <FormField label={t('queue:filter.status')}>
          <OptionSelect
            aria-label={t('queue:filter.status')}
            value={STATUSES_OF[phase].includes(status as JobStatus) ? status : ''}
            anyLabel={t('queue:filter.anyStatus')}
            options={STATUSES_OF[phase].map((s) => ({ value: s, label: t(`queue:jobStatus.${s}`) }))}
            onChange={(v) => {
              list.set({ status: v })
            }}
          />
        </FormField>
        <FormField label={t('campaigns:select.label')}>
          <CampaignSelect
            value={list.get('campaign') || null}
            onChange={(id) => {
              list.set({ campaign: id ?? undefined })
            }}
          />
        </FormField>
        <FormField label={t('queue:filter.runs')}>
          <OptionSelect
            aria-label={t('queue:filter.runs')}
            value={tests === 'only' || tests === 'none' ? tests : ''}
            anyLabel={t('queue:filter.anyRuns')}
            options={[
              { value: 'only', label: t('queue:filter.onlyTests') },
              { value: 'none', label: t('queue:filter.noTests') },
            ]}
            onChange={(v) => {
              list.set({ tests: v })
            }}
          />
        </FormField>
        <DateRangeFilter
          from={from}
          to={to}
          onFromChange={(v) => {
            list.set({ from: v })
          }}
          onToChange={(v) => {
            list.set({ to: v })
          }}
        />
        {post && (
          <span className="flex items-center gap-2 rounded-full border border-line px-3 py-1 text-sm">
            {t('queue:filter.post')}
            <Button
              size="sm"
              variant="ghost"
              onClick={() => {
                list.set({ post: undefined })
              }}
            >
              {t('queue:filter.clearPost')}
            </Button>
          </span>
        )}
      </div>
      {jobs.isError && <ErrorText error={jobs.error} />}
      <DataTable
        columns={columns}
        data={jobs.data?.data}
        getRowId={(j) => j.id}
        label={title}
        empty={empty}
        pagination={jobs.data ? list.paging(jobs.data.total) : undefined}
      />
    </div>
  )
}
