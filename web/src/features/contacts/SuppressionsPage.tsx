import { useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { messageFor } from '@/api/errors'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { DataTable } from '@/components/kit/DataTable'
import { ErrorText } from '@/components/kit/ErrorText'
import { PageHeader } from '@/components/kit/PageHeader'
import { columnHelper } from '@/components/kit/tableColumns'
import { Button } from '@/components/ui/button'
import { isolate } from '@/i18n/bidi'
import { useFormat } from '@/i18n/useFormat'
import { useListParams } from '@/lib/listParams'
import { useAccess } from '@/workspace/useAccess'
import { ContactsNav } from './ContactsNav'
import { useRemoveSuppression, useSuppressions, type Suppression } from './queries'

/** The addresses postit never emails. Only a bounce can come off the list, and only the owner takes it off. */
export function SuppressionsPage() {
  const { t } = useTranslation(['contacts', 'common'])
  const { dateTime } = useFormat()
  const owner = useAccess().own
  const params = useListParams()
  const suppressions = useSuppressions(params.page, params.pageSize)
  const remove = useRemoveSuppression()
  const [removing, setRemoving] = useState<Suppression | null>(null)

  const columns = useMemo(() => {
    const col = columnHelper<Suppression>()
    return col.columns([
      col.display({
        id: 'address',
        header: t('contacts:col.address'),
        meta: { className: 'whitespace-normal break-all' },
        cell: ({ row: { original: s } }) =>
          s.email ? (
            <bdi dir="auto">{s.email}</bdi>
          ) : (
            <span className="text-muted-foreground">{t('contacts:suppressions.notKept')}</span>
          ),
      }),
      col.display({
        id: 'reason',
        header: t('contacts:col.reason'),
        meta: { className: 'whitespace-normal' },
        cell: ({ row: { original: s } }) => (
          <div className="space-y-1">
            <div>{t(`contacts:suppressionReason.${s.reason}`)}</div>
            {s.reason !== 'bounced' && (
              <p className="text-sm text-muted-foreground">{t(`contacts:suppressions.why.${s.reason}`)}</p>
            )}
          </div>
        ),
      }),
      col.display({ id: 'date', header: t('contacts:col.date'), cell: ({ row: { original: s } }) => dateTime(s.at) }),
      col.display({
        id: 'actions',
        header: () => <span className="sr-only">{t('contacts:col.actions')}</span>,
        meta: { className: 'whitespace-normal' },
        cell: ({ row: { original: s } }) => {
          if (s.reason !== 'bounced') return null
          if (!owner) return <p className="text-sm text-muted-foreground">{t('contacts:suppressions.ownerOnly')}</p>
          return (
            <Button
              variant="outline"
              size="sm"
              aria-label={t('contacts:suppressions.removeLabel', {
                address: s.email ?? t('contacts:suppressions.notKept'),
              })}
              onClick={() => {
                setRemoving(s)
              }}
            >
              {t('contacts:suppressions.remove')}
            </Button>
          )
        },
      }),
    ])
  }, [t, dateTime, owner])

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={t('contacts:suppressions.title')}>
        <p className="text-sm text-muted-foreground">{t('contacts:suppressions.intro')}</p>
        <ContactsNav />
      </PageHeader>
      {suppressions.isError && <ErrorText error={suppressions.error} />}
      <ErrorText error={remove.error ? messageFor(remove.error) : null} />
      <DataTable
        columns={columns}
        data={suppressions.data?.data}
        getRowId={(s) => s.id}
        label={t('contacts:suppressions.title')}
        empty={<p className="text-sm text-muted-foreground">{t('contacts:suppressions.empty')}</p>}
        pagination={suppressions.data ? params.paging(suppressions.data.total) : undefined}
      />
      <ConfirmDialog
        open={removing !== null}
        title={t('contacts:suppressions.removeTitle')}
        description={
          removing?.email
            ? `${isolate(removing.email)}. ${t('contacts:suppressions.removeBody')}`
            : t('contacts:suppressions.removeBody')
        }
        confirmLabel={t('contacts:suppressions.removeButton')}
        busy={remove.isPending}
        onCancel={() => {
          setRemoving(null)
        }}
        onConfirm={() => {
          if (!removing) return
          remove.mutate(removing.id, {
            onSettled: () => {
              setRemoving(null)
            },
          })
        }}
      />
    </div>
  )
}
