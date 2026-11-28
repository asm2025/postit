import { useMemo } from 'react'
import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { messageFor } from '@/api/errors'
import { DataTable } from '@/components/kit/DataTable'
import { EmptyState } from '@/components/kit/EmptyState'
import { ErrorText } from '@/components/kit/ErrorText'
import { PageHeader } from '@/components/kit/PageHeader'
import { columnHelper } from '@/components/kit/tableColumns'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { useFormat } from '@/i18n/useFormat'
import { useAccess } from '@/workspace/useAccess'
import { presetName, useAiPresets, useAiProviders, type AiPreset, type AiProvider } from './queries'

/**
 * The workspace's AI providers. The owner manages them; a delegate who can edit sees names and
 * models, enough to pick one when writing.
 */
export function ProvidersPage() {
  const { t } = useTranslation(['ai', 'common'])
  const access = useAccess()
  const canSee = access.atLeast('edit')
  const providers = useAiProviders(canSee)
  const presets = useAiPresets()

  if (!canSee) {
    return (
      <div className="flex flex-col gap-6">
        <PageHeader title={t('ai:title')} />
        <EmptyState>{t('ai:providers.needsEdit')}</EmptyState>
      </div>
    )
  }
  return (
    <div className="flex flex-col gap-6">
      <PageHeader title={t('ai:title')}>
        {access.own ? (
          <div className="flex flex-wrap gap-3">
            <Button asChild>
              <Link to="/ai/new">{t('ai:addProvider')}</Link>
            </Button>
            <Button asChild variant="outline">
              <Link to="/ai/history">{t('ai:providers.history')}</Link>
            </Button>
          </div>
        ) : (
          <p className="text-sm text-muted-foreground">{t('ai:providers.ownerManages')}</p>
        )}
      </PageHeader>
      {providers.isPending ? (
        <p className="text-muted-foreground">{t('common:loading')}</p>
      ) : providers.isError ? (
        <ErrorText error={messageFor(providers.error)} />
      ) : (
        <ProviderTable providers={providers.data} presets={presets.data} owner={access.own} />
      )}
    </div>
  )
}

function ProviderTable({
  providers,
  presets,
  owner,
}: {
  providers: AiProvider[]
  presets: AiPreset[] | undefined
  owner: boolean
}) {
  const { t } = useTranslation('ai')
  const { number } = useFormat()
  const columns = useMemo(() => {
    const col = columnHelper<AiProvider>()
    return col.columns([
      col.display({
        id: 'name',
        header: t('providers.col.name'),
        cell: ({ row: { original: p } }) =>
          p.view === 'owner' ? (
            <Link to={`/ai/${p.id}`} className="font-medium underline">
              <bdi dir="auto">{p.name}</bdi>
            </Link>
          ) : (
            <bdi dir="auto" className="font-medium">
              {p.name}
            </bdi>
          ),
      }),
      col.display({
        id: 'preset',
        header: t('providers.col.preset'),
        cell: ({ row: { original: p } }) => <bdi dir="auto">{presetName(p, presets)}</bdi>,
      }),
      col.display({
        id: 'default',
        header: t('providers.col.default'),
        cell: ({ row: { original: p } }) =>
          p.is_default ? <Badge variant="secondary">{t('providers.default')}</Badge> : null,
      }),
      ...(owner
        ? [
            col.display({
              id: 'key',
              header: t('providers.col.key'),
              cell: ({ row: { original: p } }) =>
                p.view === 'owner' && p.has_key ? t('providers.keySet') : t('providers.keyMissing'),
            }),
            col.display({
              id: 'models',
              header: t('providers.col.models'),
              meta: { className: 'tabular-nums' },
              cell: ({ row: { original: p } }) => number(p.models.length),
            }),
          ]
        : [
            col.display({
              id: 'models',
              header: t('providers.col.models'),
              meta: { ltr: true, className: 'whitespace-normal' },
              cell: ({ row: { original: p } }) => p.models.map((m) => m.id).join(', '),
            }),
          ]),
    ])
  }, [t, presets, owner, number])
  return (
    <DataTable
      label={t('providers.tableLabel')}
      columns={columns}
      data={providers}
      getRowId={(p) => p.id}
      empty={<EmptyState>{owner ? t('providers.emptyOwner') : t('providers.emptyDelegate')}</EmptyState>}
    />
  )
}
