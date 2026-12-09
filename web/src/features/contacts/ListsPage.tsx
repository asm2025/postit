import { useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { messageFor } from '@/api/errors'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { DataTable } from '@/components/kit/DataTable'
import { ErrorText } from '@/components/kit/ErrorText'
import { PageHeader } from '@/components/kit/PageHeader'
import { columnHelper } from '@/components/kit/tableColumns'
import { Button } from '@/components/ui/button'
import { Dialog, DialogContent, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { isolate } from '@/i18n/bidi'
import { useFormat } from '@/i18n/useFormat'
import { useListParams } from '@/lib/listParams'
import { useAccess } from '@/workspace/useAccess'
import { ContactsNav } from './ContactsNav'
import { useContactLists, useDeleteList, useSaveList, type ContactList } from './queries'

function ListDialog({ list, onClose }: { list?: ContactList; onClose: () => void }) {
  const { t } = useTranslation(['contacts', 'common'])
  const save = useSaveList()
  const [name, setName] = useState(list?.name ?? '')
  const submit = () => {
    save.mutate({ id: list?.id, name: name.trim() }, { onSuccess: onClose })
  }
  return (
    <Dialog
      open
      onOpenChange={(o) => {
        if (!o) onClose()
      }}
    >
      <DialogContent>
        <DialogHeader>
          <DialogTitle>
            {list ? t('contacts:lists.dialog.renameTitle') : t('contacts:lists.dialog.createTitle')}
          </DialogTitle>
        </DialogHeader>
        <div className="flex flex-col gap-1.5">
          <Label htmlFor="list-name">{t('contacts:lists.dialog.name')}</Label>
          <Input
            id="list-name"
            dir="auto"
            maxLength={100}
            value={name}
            onChange={(e) => {
              setName(e.target.value)
            }}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && name.trim() !== '' && !save.isPending) submit()
            }}
          />
        </div>
        <ErrorText error={save.error ? messageFor(save.error) : null} />
        <DialogFooter>
          <Button variant="outline" onClick={onClose}>
            {t('common:actions.cancel')}
          </Button>
          <Button disabled={save.isPending || name.trim() === ''} onClick={submit}>
            {t('contacts:lists.dialog.save')}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}

/** The owner's contact lists. A row opens the contacts page filtered by the list. */
export function ListsPage() {
  const { t } = useTranslation(['contacts', 'common'])
  const { date, number } = useFormat()
  const canEdit = useAccess().atLeast('edit')
  const params = useListParams()
  const lists = useContactLists(params.page, params.pageSize)
  const remove = useDeleteList()
  const [dialog, setDialog] = useState<{ list?: ContactList } | null>(null)
  const [deleting, setDeleting] = useState<ContactList | null>(null)

  const columns = useMemo(() => {
    const col = columnHelper<ContactList>()
    return col.columns([
      col.display({
        id: 'name',
        header: t('contacts:col.listName'),
        meta: { className: 'whitespace-normal' },
        cell: ({ row: { original: l } }) => (
          <Link
            to={`/contacts?list=${l.id}`}
            aria-label={t('contacts:lists.open', { name: l.name })}
            className="font-medium underline-offset-2 hover:underline"
          >
            <bdi dir="auto">{l.name}</bdi>
          </Link>
        ),
      }),
      col.display({
        id: 'members',
        header: t('contacts:col.members'),
        cell: ({ row: { original: l } }) => number(l.members),
      }),
      col.display({
        id: 'updated',
        header: t('contacts:col.updated'),
        cell: ({ row: { original: l } }) => date(l.updated_at),
      }),
      ...(canEdit
        ? [
            col.display({
              id: 'actions',
              header: () => <span className="sr-only">{t('contacts:col.actions')}</span>,
              cell: ({ row: { original: l } }) => (
                <div className="flex gap-2">
                  <Button
                    variant="outline"
                    size="sm"
                    aria-label={t('contacts:lists.rename', { name: l.name })}
                    onClick={() => {
                      setDialog({ list: l })
                    }}
                  >
                    {t('common:actions.edit')}
                  </Button>
                  <Button
                    variant="outline"
                    size="sm"
                    aria-label={t('contacts:lists.delete', { name: l.name })}
                    onClick={() => {
                      setDeleting(l)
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
  }, [t, date, number, canEdit])

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={t('contacts:lists.title')}>
        <p className="text-sm text-muted-foreground">{t('contacts:lists.intro')}</p>
        <ContactsNav />
        {canEdit && (
          <div>
            <Button
              onClick={() => {
                setDialog({})
              }}
            >
              {t('contacts:lists.create')}
            </Button>
          </div>
        )}
      </PageHeader>
      {lists.isError && <ErrorText error={lists.error} />}
      <DataTable
        columns={columns}
        data={lists.data?.data}
        getRowId={(l) => l.id}
        label={t('contacts:lists.title')}
        empty={<p className="text-sm text-muted-foreground">{t('contacts:lists.empty')}</p>}
        pagination={lists.data ? params.paging(lists.data.total) : undefined}
      />
      {dialog && (
        <ListDialog
          key={dialog.list?.id ?? 'new'}
          list={dialog.list}
          onClose={() => {
            setDialog(null)
          }}
        />
      )}
      <ErrorText error={remove.error ? messageFor(remove.error) : null} />
      <ConfirmDialog
        open={deleting !== null}
        title={t('contacts:lists.deleteTitle')}
        description={
          deleting ? `${isolate(deleting.name)}. ${t('contacts:lists.deleteBody')}` : t('contacts:lists.deleteBody')
        }
        confirmLabel={t('contacts:lists.deleteButton')}
        destructive
        busy={remove.isPending}
        onCancel={() => {
          setDeleting(null)
        }}
        onConfirm={() => {
          if (!deleting) return
          remove.mutate(deleting.id, {
            onSettled: () => {
              setDeleting(null)
            },
          })
        }}
      />
    </div>
  )
}
