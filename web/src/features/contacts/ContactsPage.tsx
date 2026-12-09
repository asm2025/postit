import { useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Link, useNavigate } from 'react-router'
import { messageFor } from '@/api/errors'
import { DataTable } from '@/components/kit/DataTable'
import { ErrorText } from '@/components/kit/ErrorText'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { PageHeader } from '@/components/kit/PageHeader'
import { columnHelper } from '@/components/kit/tableColumns'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { useFormat } from '@/i18n/useFormat'
import { useListParams } from '@/lib/listParams'
import { useAccess } from '@/workspace/useAccess'
import { ContactDialog } from './ContactDialog'
import { ContactsNav, IMPORT_PATH } from './ContactsNav'
import { ListMembers } from './ListMembers'
import {
  CONTACT_STATUSES,
  useContactLists,
  useContacts,
  useExportContacts,
  type Contact,
  type ContactStatus,
} from './queries'
import { useUrlText } from './useUrlText'

const isStatus = (value: string): value is ContactStatus => (CONTACT_STATUSES as readonly string[]).includes(value)

/** The people the owner emails. Reading needs `view`, changing needs `edit`; importing and exporting are the owner's. */
export function ContactsPage() {
  const { t } = useTranslation(['contacts', 'common'])
  const { date } = useFormat()
  const access = useAccess()
  const canEdit = access.atLeast('edit')
  const navigate = useNavigate()
  const list = useListParams()
  const [search, setSearch] = useUrlText(list, 'q')
  const [tagText, setTagText] = useUrlText(list, 'tag')
  const listId = list.get('list')
  const statusParam = list.get('status')
  const status = isStatus(statusParam) ? statusParam : undefined
  const contacts = useContacts({
    q: list.get('q') || undefined,
    listId: listId || undefined,
    tag: list.get('tag') || undefined,
    status,
    page: list.page,
    pageSize: list.pageSize,
  })
  const lists = useContactLists(1, 100)
  const exporter = useExportContacts()
  const [adding, setAdding] = useState(false)
  const filtered = Boolean(list.get('q') || listId || list.get('tag') || status)

  const columns = useMemo(() => {
    const col = columnHelper<Contact>()
    return col.columns([
      col.display({
        id: 'email',
        header: t('contacts:col.email'),
        meta: { className: 'whitespace-normal break-all' },
        cell: ({ row: { original: c } }) => (
          <Link to={`/contacts/${c.id}`} className="font-medium underline-offset-2 hover:underline">
            <bdi dir="auto">{c.email}</bdi>
          </Link>
        ),
      }),
      col.display({
        id: 'name',
        header: t('contacts:col.name'),
        meta: { className: 'whitespace-normal' },
        cell: ({ row: { original: c } }) => {
          const name = [c.first_name, c.last_name].filter(Boolean).join(' ')
          return name ? (
            <bdi dir="auto">{name}</bdi>
          ) : (
            <span className="text-muted-foreground">{t('contacts:noName')}</span>
          )
        },
      }),
      col.display({
        id: 'status',
        header: t('contacts:col.status'),
        cell: ({ row: { original: c } }) => t(`contacts:status.${c.status}`),
      }),
      col.display({
        id: 'tags',
        header: t('contacts:col.tags'),
        meta: { className: 'whitespace-normal' },
        cell: ({ row: { original: c } }) => (
          <span className="flex flex-wrap gap-1">
            {c.tags.map((tag) => (
              <span key={tag} className="rounded-full border border-line bg-raised px-2 text-sm">
                <bdi dir="auto">{tag}</bdi>
              </span>
            ))}
          </span>
        ),
      }),
      col.display({
        id: 'updated',
        header: t('contacts:col.updated'),
        cell: ({ row: { original: c } }) => date(c.updated_at),
      }),
    ])
  }, [t, date])

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={t('contacts:title')}>
        <p className="text-sm text-muted-foreground">{t('contacts:intro')}</p>
        <ContactsNav />
        <div className="flex flex-wrap items-center gap-3">
          {canEdit && (
            <Button
              onClick={() => {
                setAdding(true)
              }}
            >
              {t('contacts:add')}
            </Button>
          )}
          {access.own && (
            <div className="ms-auto flex flex-wrap gap-3">
              <Button
                variant="outline"
                disabled={exporter.isPending}
                onClick={() => {
                  exporter.mutate(listId || undefined)
                }}
              >
                {exporter.isPending ? t('contacts:exporting') : t('contacts:export')}
              </Button>
              <Button variant="outline" asChild>
                <Link to={IMPORT_PATH}>{t('contacts:import')}</Link>
              </Button>
            </div>
          )}
        </div>
        <div className="flex flex-wrap items-center gap-3">
          <Input
            dir="auto"
            type="search"
            className="w-64"
            maxLength={100}
            aria-label={t('contacts:search.label')}
            placeholder={t('contacts:search.label')}
            value={search}
            onChange={(e) => {
              setSearch(e.target.value)
            }}
          />
          <OptionSelect
            aria-label={t('contacts:filter.list')}
            value={listId}
            anyLabel={t('contacts:filter.listAny')}
            options={(lists.data?.data ?? []).map((l) => ({ value: l.id, label: l.name }))}
            onChange={(v) => {
              list.set({ list: v || undefined })
            }}
          />
          <OptionSelect
            aria-label={t('contacts:filter.status')}
            value={status ?? ''}
            anyLabel={t('contacts:filter.statusAny')}
            options={CONTACT_STATUSES.map((s) => ({ value: s, label: t(`contacts:status.${s}`) }))}
            onChange={(v) => {
              list.set({ status: v || undefined })
            }}
          />
          <Input
            dir="auto"
            className="w-40"
            maxLength={100}
            aria-label={t('contacts:filter.tag')}
            placeholder={t('contacts:filter.tag')}
            value={tagText}
            onChange={(e) => {
              setTagText(e.target.value)
            }}
          />
        </div>
      </PageHeader>
      {listId && (
        <ListMembers
          listId={listId}
          onClear={() => {
            list.set({ list: undefined })
          }}
        />
      )}
      {contacts.isError && <ErrorText error={contacts.error} />}
      <ErrorText error={exporter.error ? messageFor(exporter.error) : null} />
      <DataTable
        columns={columns}
        data={contacts.data?.data}
        getRowId={(c) => c.id}
        label={t('contacts:title')}
        empty={
          <p className="text-sm text-muted-foreground">
            {filtered ? t('contacts:emptyFiltered') : t('contacts:empty')}
          </p>
        }
        pagination={contacts.data ? list.paging(contacts.data.total) : undefined}
      />
      {adding && (
        <ContactDialog
          onClose={() => {
            setAdding(false)
          }}
          onSaved={(c) => {
            void navigate(`/contacts/${c.id}`)
          }}
        />
      )}
    </div>
  )
}
