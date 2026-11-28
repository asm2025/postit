import { useMemo } from 'react'
import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { messageFor } from '@/api/errors'
import { DataTable } from '@/components/kit/DataTable'
import { EmptyState } from '@/components/kit/EmptyState'
import { ErrorText } from '@/components/kit/ErrorText'
import { PageHeader } from '@/components/kit/PageHeader'
import { columnHelper } from '@/components/kit/tableColumns'
import { Button } from '@/components/ui/button'
import { useGranted } from '@/features/delegations/queries'
import { useMe } from '@/features/me/useMe'
import { createdByLabel } from '@/features/queue/createdBy'
import { useFormat } from '@/i18n/useFormat'
import { useListParams } from '@/lib/listParams'
import { useWorkspace } from '@/workspace/context'
import { useGenerations, type AiGeneration } from './queries'

/** The owner's record of every generation: who asked, what it cost, how it ended, and the prompt when kept. */
export function HistoryPage() {
  const { t } = useTranslation(['ai', 'queue', 'common'])
  const { dateTime, number } = useFormat()
  const list = useListParams()
  const me = useMe()
  const workspace = useWorkspace()
  const granted = useGranted(1, 100)
  const generations = useGenerations(list.page, list.pageSize)

  const columns = useMemo(() => {
    const ctx = {
      me: me.data?.id ?? null,
      ownerId: workspace.current?.owner.id ?? null,
      ownerName: workspace.current?.owner.display_name ?? null,
      delegates: (granted.data?.data ?? []).map((d) => ({ id: d.delegate.id, name: d.delegate.display_name })),
    }
    const who = (actor: string | null | undefined) => {
      // The server clears the actor of a user who was deleted.
      if (actor == null) return t('ai:history.gone')
      const label = createdByLabel(actor, ctx)
      return label.kind === 'you' ? t('ai:history.you') : label.kind === 'named' ? label.name : t('ai:history.someone')
    }
    const col = columnHelper<AiGeneration>()
    return col.columns([
      col.display({
        id: 'when',
        header: t('ai:history.col.when'),
        cell: ({ row: { original: g } }) => dateTime(g.created_at),
      }),
      col.display({
        id: 'who',
        header: t('ai:history.col.who'),
        cell: ({ row: { original: g } }) => <bdi dir="auto">{who(g.actor)}</bdi>,
      }),
      col.display({
        id: 'mode',
        header: t('ai:history.col.mode'),
        cell: ({ row: { original: g } }) => t(`ai:mode.${g.mode}`),
      }),
      col.display({
        id: 'provider',
        header: t('ai:history.col.provider'),
        cell: ({ row: { original: g } }) =>
          g.provider_name ? <bdi dir="auto">{g.provider_name}</bdi> : t('ai:history.deletedProvider'),
      }),
      col.display({
        id: 'model',
        header: t('ai:history.col.model'),
        meta: { ltr: true },
        cell: ({ row: { original: g } }) => g.model,
      }),
      col.display({
        id: 'outcome',
        header: t('ai:history.col.outcome'),
        cell: ({ row: { original: g } }) => t(`ai:outcome.${g.outcome}`),
      }),
      col.display({
        id: 'tokens',
        header: t('ai:history.col.tokens'),
        meta: { className: 'tabular-nums' },
        cell: ({ row: { original: g } }) =>
          g.input_tokens == null && g.output_tokens == null
            ? '—'
            : `${g.input_tokens == null ? '—' : number(g.input_tokens)} / ${g.output_tokens == null ? '—' : number(g.output_tokens)}`,
      }),
      col.display({
        id: 'prompt',
        header: t('ai:history.col.prompt'),
        meta: { className: 'max-w-xs whitespace-normal' },
        cell: ({ row: { original: g } }) =>
          g.prompt ? (
            <details>
              <summary className="cursor-pointer text-sm underline">{t('ai:history.showPrompt')}</summary>
              <p dir="auto" className="mt-1 text-sm break-words whitespace-pre-wrap">
                {g.prompt}
              </p>
            </details>
          ) : (
            <span className="text-muted-foreground">{t('ai:history.notKept')}</span>
          ),
      }),
      col.display({
        id: 'post',
        header: t('ai:history.col.post'),
        cell: ({ row: { original: g } }) =>
          g.post_id ? (
            <Link to={`/compose/${g.post_id}`} className="underline">
              {t('ai:history.openPost')}
            </Link>
          ) : null,
      }),
    ])
  }, [t, dateTime, number, me.data, workspace, granted.data])

  return (
    <div className="flex flex-col gap-6">
      <PageHeader eyebrow={t('ai:title')} title={t('ai:history.title')}>
        <Button asChild variant="outline" size="sm">
          <Link to="/ai">{t('ai:history.back')}</Link>
        </Button>
      </PageHeader>
      {generations.isError ? (
        <ErrorText error={messageFor(generations.error)} />
      ) : (
        <DataTable
          label={t('ai:history.tableLabel')}
          columns={columns}
          data={generations.data?.data}
          getRowId={(g) => g.id}
          empty={<EmptyState>{t('ai:history.empty')}</EmptyState>}
          pagination={generations.data ? list.paging(generations.data.total) : undefined}
        />
      )}
    </div>
  )
}
