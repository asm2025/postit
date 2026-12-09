import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { useNavigate, useParams } from 'react-router'
import { ApiError, messageFor } from '@/api/errors'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { DangerZone } from '@/components/kit/DangerZone'
import { ErrorText } from '@/components/kit/ErrorText'
import { FactList } from '@/components/kit/FactList'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { PageHeader } from '@/components/kit/PageHeader'
import { Button } from '@/components/ui/button'
import { useFormat } from '@/i18n/useFormat'
import { useAccess } from '@/workspace/useAccess'
import { ContactDialog } from './ContactDialog'
import { useContact, useContactListsOf, useContactLists, useDeleteContact, useListMembership } from './queries'

/** One contact: its details, the lists it is in, and (with `edit`) the means to change them. */
export function ContactPage() {
  const { t } = useTranslation(['contacts', 'common'])
  const { dateTime } = useFormat()
  const canEdit = useAccess().atLeast('edit')
  const id = useParams().id ?? ''
  const navigate = useNavigate()
  const contact = useContact(id)
  const memberOf = useContactListsOf(id)
  const allLists = useContactLists(1, 100)
  const membership = useListMembership()
  const remove = useDeleteContact()
  const [editing, setEditing] = useState(false)
  const [deleting, setDeleting] = useState(false)
  const [picked, setPicked] = useState('')

  if (contact.isError) {
    const gone = contact.error instanceof ApiError && contact.error.status === 404
    return <ErrorText error={gone ? t('contacts:page.notFound') : contact.error} />
  }
  const c = contact.data
  if (!c) return null

  const none = <span className="text-muted-foreground">{t('contacts:page.none')}</span>
  const name = [c.first_name, c.last_name].filter(Boolean).join(' ')
  const fields = Object.entries(c.fields)
  const inLists = memberOf.data ?? []
  const available = (allLists.data?.data ?? []).filter((l) => !inLists.some((m) => m.id === l.id))

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={<bdi dir="auto">{c.email}</bdi>}>
        {canEdit && (
          <div>
            <Button
              variant="outline"
              onClick={() => {
                setEditing(true)
              }}
            >
              {t('contacts:page.edit')}
            </Button>
          </div>
        )}
      </PageHeader>
      <FactList
        facts={[
          [t('contacts:page.facts.name'), name ? <bdi dir="auto">{name}</bdi> : none],
          [t('contacts:page.facts.status'), t(`contacts:status.${c.status}`)],
          [t('contacts:page.facts.statusChanged'), dateTime(c.status_changed_at)],
          [t('contacts:page.facts.locale'), c.locale ? <bdi dir="ltr">{c.locale}</bdi> : none],
          [
            t('contacts:page.facts.tags'),
            c.tags.length > 0 ? (
              <span className="flex flex-wrap gap-1">
                {c.tags.map((tag) => (
                  <span key={tag} className="rounded-full border border-line bg-raised px-2">
                    <bdi dir="auto">{tag}</bdi>
                  </span>
                ))}
              </span>
            ) : (
              none
            ),
          ],
          [t('contacts:page.facts.consentSource'), c.consent_source ? <bdi dir="auto">{c.consent_source}</bdi> : none],
          [t('contacts:page.facts.consentAt'), c.consent_at ? dateTime(c.consent_at) : none],
          [
            t('contacts:page.facts.fields'),
            fields.length > 0 ? (
              <ul>
                {fields.map(([k, v]) => (
                  <li key={k}>
                    <bdi dir="auto">{k}</bdi>: <bdi dir="auto">{String(v)}</bdi>
                  </li>
                ))}
              </ul>
            ) : (
              none
            ),
          ],
          [t('contacts:page.facts.created'), dateTime(c.created_at)],
          [t('contacts:page.facts.updated'), dateTime(c.updated_at)],
        ]}
      />
      <section className="space-y-3">
        <h2 className="text-lg font-semibold">{t('contacts:page.lists')}</h2>
        {inLists.length === 0 ? (
          <p className="text-sm text-muted-foreground">{t('contacts:page.notInAnyList')}</p>
        ) : (
          <ul className="flex flex-wrap gap-2">
            {inLists.map((l) => (
              <li
                key={l.id}
                className="inline-flex items-center gap-1 rounded-full border border-line bg-raised ps-3 pe-1"
              >
                <bdi dir="auto">{l.name}</bdi>
                {canEdit && (
                  <Button
                    variant="ghost"
                    size="sm"
                    disabled={membership.isPending}
                    aria-label={t('contacts:page.removeFromList', { name: l.name })}
                    onClick={() => {
                      membership.mutate({ listId: l.id, contactId: c.id, member: false })
                    }}
                  >
                    {t('contacts:page.remove')}
                  </Button>
                )}
              </li>
            ))}
          </ul>
        )}
        {canEdit &&
          (available.length === 0 ? (
            inLists.length > 0 && <p className="text-sm text-muted-foreground">{t('contacts:page.noMoreLists')}</p>
          ) : (
            <div className="flex flex-wrap items-center gap-2">
              <OptionSelect
                aria-label={t('contacts:page.addToList')}
                value={picked}
                anyLabel={t('contacts:page.addToListPlaceholder')}
                options={available.map((l) => ({ value: l.id, label: l.name }))}
                onChange={setPicked}
              />
              <Button
                variant="outline"
                disabled={picked === '' || membership.isPending}
                onClick={() => {
                  membership.mutate(
                    { listId: picked, contactId: c.id, member: true },
                    {
                      onSuccess: () => {
                        setPicked('')
                      },
                    },
                  )
                }}
              >
                {t('contacts:page.addToListButton')}
              </Button>
            </div>
          ))}
        <ErrorText error={membership.error ? messageFor(membership.error) : null} />
      </section>
      {canEdit && (
        <DangerZone description={t('contacts:page.deleteBody')} pinned>
          <Button
            variant="destructive"
            onClick={() => {
              setDeleting(true)
            }}
          >
            {t('contacts:page.deleteButton')}
          </Button>
        </DangerZone>
      )}
      {editing && (
        <ContactDialog
          contact={c}
          onClose={() => {
            setEditing(false)
          }}
        />
      )}
      <ErrorText error={remove.error ? messageFor(remove.error) : null} />
      <ConfirmDialog
        open={deleting}
        title={t('contacts:page.deleteTitle')}
        description={t('contacts:page.deleteBody')}
        confirmLabel={t('contacts:page.deleteButton')}
        destructive
        busy={remove.isPending}
        onCancel={() => {
          setDeleting(false)
        }}
        onConfirm={() => {
          remove.mutate(id, {
            onSuccess: () => {
              void navigate('/contacts')
            },
            onSettled: () => {
              setDeleting(false)
            },
          })
        }}
      />
    </div>
  )
}
