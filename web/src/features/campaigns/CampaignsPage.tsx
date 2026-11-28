import { useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { messageFor } from '@/api/errors'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { DataTable } from '@/components/kit/DataTable'
import { ErrorText } from '@/components/kit/ErrorText'
import { PageHeader } from '@/components/kit/PageHeader'
import { columnHelper } from '@/components/kit/tableColumns'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Switch } from '@/components/ui/switch'
import { isolate } from '@/i18n/bidi'
import { useFormat } from '@/i18n/useFormat'
import { useListParams } from '@/lib/listParams'
import { useAccess } from '@/workspace/useAccess'
import { CampaignDialog } from './CampaignDialog'
import { useCampaigns, useDeleteCampaign, useSaveCampaign, type Campaign } from './queries'

/** Groups of posts that belong together. Anyone with access can read them; changing them needs `edit`. */
export function CampaignsPage() {
  const { t } = useTranslation(['campaigns', 'common'])
  const { date } = useFormat()
  const canEdit = useAccess().atLeast('edit')
  const list = useListParams()
  const showArchived = list.get('archived') === '1'
  const campaigns = useCampaigns({ includeArchived: showArchived, page: list.page, pageSize: list.pageSize })
  const save = useSaveCampaign()
  const remove = useDeleteCampaign()
  const [dialog, setDialog] = useState<{ campaign?: Campaign } | null>(null)
  const [deleting, setDeleting] = useState<Campaign | null>(null)

  const columns = useMemo(() => {
    const col = columnHelper<Campaign>()
    const day = (iso: string) => date(`${iso}T00:00:00Z`, { dateStyle: 'medium', timeZone: 'UTC' })
    return col.columns([
      col.display({
        id: 'color',
        header: () => <span className="sr-only">{t('campaigns:col.color')}</span>,
        cell: ({ row: { original: c } }) =>
          c.color ? (
            <span
              aria-hidden="true"
              className="inline-block size-4 rounded-full"
              style={{ backgroundColor: c.color }}
            />
          ) : null,
      }),
      col.display({
        id: 'name',
        header: t('campaigns:col.name'),
        meta: { className: 'whitespace-normal' },
        cell: ({ row: { original: c } }) => (
          <span className="flex flex-wrap items-center gap-2">
            <bdi dir="auto" className="font-medium">
              {c.name}
            </bdi>
            {c.archived && <Badge variant="outline">{t('campaigns:archivedBadge')}</Badge>}
          </span>
        ),
      }),
      col.display({
        id: 'dates',
        header: t('campaigns:col.dates'),
        cell: ({ row: { original: c } }) => {
          if (c.starts_on && c.ends_on) return t('campaigns:dates', { from: day(c.starts_on), to: day(c.ends_on) })
          if (c.starts_on) return t('campaigns:from', { date: day(c.starts_on) })
          if (c.ends_on) return t('campaigns:until', { date: day(c.ends_on) })
          return <span className="text-muted-foreground">{t('campaigns:noDates')}</span>
        },
      }),
      ...(canEdit
        ? [
            col.display({
              id: 'actions',
              header: () => <span className="sr-only">{t('campaigns:col.actions')}</span>,
              cell: ({ row: { original: c } }) => (
                <div className="flex gap-2">
                  <Button
                    variant="outline"
                    size="sm"
                    aria-label={t('campaigns:edit', { name: c.name })}
                    onClick={() => {
                      setDialog({ campaign: c })
                    }}
                  >
                    {t('common:actions.edit')}
                  </Button>
                  <Button
                    variant="outline"
                    size="sm"
                    disabled={save.isPending}
                    aria-label={
                      c.archived
                        ? t('campaigns:restoreLabel', { name: c.name })
                        : t('campaigns:archiveLabel', { name: c.name })
                    }
                    onClick={() => {
                      save.mutate({ id: c.id, body: { archived: !c.archived } })
                    }}
                  >
                    {c.archived ? t('campaigns:restore') : t('campaigns:archive')}
                  </Button>
                  <Button
                    variant="outline"
                    size="sm"
                    aria-label={t('campaigns:deleteLabel', { name: c.name })}
                    onClick={() => {
                      setDeleting(c)
                    }}
                  >
                    {t('common:actions.delete')}
                  </Button>
                </div>
              ),
            }),
          ]
        : []),
    ])
  }, [t, date, canEdit, save])

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={t('campaigns:title')}>
        <p className="text-sm text-muted-foreground">{t('campaigns:intro')}</p>
        <div className="flex flex-wrap items-center gap-3">
          {canEdit && (
            <Button
              onClick={() => {
                setDialog({})
              }}
            >
              {t('campaigns:create')}
            </Button>
          )}
          <label className="ms-auto flex items-center gap-2 text-sm">
            <Switch
              checked={showArchived}
              onCheckedChange={(on) => {
                list.set({ archived: on ? '1' : undefined })
              }}
            />
            {t('campaigns:showArchived')}
          </label>
        </div>
      </PageHeader>
      {campaigns.isError && <ErrorText error={campaigns.error} />}
      <ErrorText error={save.error ? messageFor(save.error) : null} />
      <DataTable
        columns={columns}
        data={campaigns.data?.data}
        getRowId={(c) => c.id}
        label={t('campaigns:title')}
        empty={<p className="text-sm text-muted-foreground">{t('campaigns:empty')}</p>}
        pagination={campaigns.data ? list.paging(campaigns.data.total) : undefined}
      />
      {dialog && (
        <CampaignDialog
          key={dialog.campaign?.id ?? 'new'}
          campaign={dialog.campaign}
          onClose={() => {
            setDialog(null)
          }}
        />
      )}
      <ErrorText error={remove.error ? messageFor(remove.error) : null} />
      <ConfirmDialog
        open={deleting !== null}
        title={t('campaigns:delete.title')}
        description={deleting ? `${isolate(deleting.name)}. ${t('campaigns:delete.body')}` : t('campaigns:delete.body')}
        confirmLabel={t('campaigns:delete.button')}
        destructive
        busy={remove.isPending}
        onCancel={() => {
          setDeleting(null)
        }}
        onConfirm={() => {
          if (!deleting) return
          remove.mutate(deleting.id, {
            onSuccess: () => {
              setDeleting(null)
            },
          })
        }}
      />
    </div>
  )
}
