import { X } from 'lucide-react'
import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { ApiError, messageFor } from '@/api/errors'
import { ErrorText } from '@/components/kit/ErrorText'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { TagInput } from '@/components/kit/TagInput'
import { Button } from '@/components/ui/button'
import { Dialog, DialogContent, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { useFormat } from '@/i18n/useFormat'
import { useSaveContact, type Contact, type ContactInput, type ContactPatch, type ContactStatus } from './queries'

interface FieldRow {
  key: string
  value: string
}

const rowsOf = (fields: Contact['fields']): FieldRow[] =>
  Object.entries(fields as Record<string, unknown>).map(([key, value]) => ({ key, value: String(value) }))

/** The rows with a name, as the object the API takes (a later row with the same name wins). */
const fieldsOf = (rows: FieldRow[]): Record<string, string> =>
  Object.fromEntries(rows.filter((r) => r.key.trim() !== '').map((r) => [r.key.trim(), r.value]))

const dayOf = (iso: string | null | undefined) => (iso ? iso.slice(0, 10) : '')
const sameList = (a: readonly string[], b: readonly string[]) => a.length === b.length && a.every((x, i) => x === b[i])

/**
 * The most characters a name or a custom field's value may hold: the server's `MERGE_VALUE_MAX_CHARS`, since each fills
 * a merge tag in every campaign. `maxLength` counts UTF-16 units, so a value of emoji stops a little earlier.
 */
const MERGE_VALUE_MAX_CHARS = 256

/** The statuses a person can set by hand; bounced and complained come from the mail system. */
const SETTABLE: readonly ContactStatus[] = ['subscribed', 'unsubscribed']

/**
 * Adds a contact or edits one. The address is set once; an edit sends only what changed. Adding an address the owner
 * already has updates that contact, so the caller opens the contact it gets back.
 */
export function ContactDialog({
  contact,
  onClose,
  onSaved,
}: {
  contact?: Contact
  onClose: () => void
  onSaved?: (contact: Contact) => void
}) {
  const { t } = useTranslation(['contacts', 'common'])
  const { number } = useFormat()
  const save = useSaveContact()
  const [email, setEmail] = useState(contact?.email ?? '')
  const [firstName, setFirstName] = useState(contact?.first_name ?? '')
  const [lastName, setLastName] = useState(contact?.last_name ?? '')
  const [locale, setLocale] = useState(contact?.locale ?? '')
  const [tags, setTags] = useState<string[]>(contact?.tags ?? [])
  const [rows, setRows] = useState<FieldRow[]>(contact ? rowsOf(contact.fields) : [])
  const [source, setSource] = useState(contact?.consent_source ?? '')
  const [consentDay, setConsentDay] = useState(dayOf(contact?.consent_at))
  const [status, setStatus] = useState<ContactStatus>(contact?.status ?? 'subscribed')

  const settable = !contact || SETTABLE.includes(contact.status)
  const unsubscribing = contact !== undefined && settable && status === 'unsubscribed' && contact.status !== status
  // A new contact needs its consent source; an edit keeps the stored one (which may be empty) unless a new one is given.
  const canSave = contact !== undefined || (email.trim() !== '' && source.trim() !== '')

  const submit = () => {
    const done = (saved: Contact) => {
      onClose()
      onSaved?.(saved)
    }
    const text = (value: string) => value.trim() || null
    const at = (day: string) => new Date(`${day}T00:00:00Z`).toISOString()
    if (!contact) {
      const body: ContactInput = { email: email.trim(), consent_source: source.trim() }
      if (firstName.trim()) body.first_name = firstName.trim()
      if (lastName.trim()) body.last_name = lastName.trim()
      if (locale.trim()) body.locale = locale.trim()
      if (tags.length > 0) body.tags = tags
      const fields = fieldsOf(rows)
      if (Object.keys(fields).length > 0) body.fields = fields as ContactInput['fields']
      if (consentDay) body.consent_at = at(consentDay)
      save.mutate({ body }, { onSuccess: done })
      return
    }
    const patch: ContactPatch = {}
    if (text(firstName) !== (contact.first_name ?? null)) patch.first_name = text(firstName)
    if (text(lastName) !== (contact.last_name ?? null)) patch.last_name = text(lastName)
    if (text(locale) !== (contact.locale ?? null)) patch.locale = text(locale)
    if (!sameList(tags, contact.tags)) patch.tags = tags
    const fields = fieldsOf(rows)
    if (JSON.stringify(fields) !== JSON.stringify(fieldsOf(rowsOf(contact.fields)))) {
      patch.fields = fields as ContactPatch['fields']
    }
    if (source.trim() !== '' && source.trim() !== (contact.consent_source ?? '')) patch.consent_source = source.trim()
    if (consentDay !== dayOf(contact.consent_at) && consentDay) patch.consent_at = at(consentDay)
    if (settable && status !== contact.status) patch.status = status
    if (Object.keys(patch).length === 0) {
      onClose()
      return
    }
    save.mutate({ id: contact.id, body: patch }, { onSuccess: done })
  }

  const failed = save.error instanceof ApiError ? save.error : null
  const error =
    failed?.code === 'owner_only' && status === 'subscribed'
      ? t('contacts:dialog.ownerOnlySubscribe')
      : failed?.code === 'contact_limit_exceeded' && failed.limit !== undefined
        ? t('contacts:dialog.limitReached', { limit: number(failed.limit) })
        : save.error
          ? messageFor(save.error)
          : null

  return (
    <Dialog
      open
      onOpenChange={(o) => {
        if (!o) onClose()
      }}
    >
      <DialogContent className="max-h-[90dvh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>{contact ? t('contacts:dialog.editTitle') : t('contacts:dialog.createTitle')}</DialogTitle>
        </DialogHeader>
        <div className="flex flex-col gap-1.5">
          <Label htmlFor="contact-email">{t('contacts:dialog.email')}</Label>
          <Input
            id="contact-email"
            type="email"
            dir="auto"
            readOnly={contact !== undefined}
            aria-describedby={contact ? undefined : 'contact-email-hint'}
            value={email}
            onChange={(e) => {
              setEmail(e.target.value)
            }}
          />
          {!contact && (
            <p id="contact-email-hint" className="text-sm text-muted-foreground">
              {t('contacts:dialog.emailExists')}
            </p>
          )}
        </div>
        <div className="grid grid-cols-2 gap-3">
          <div className="flex flex-col gap-1.5">
            <Label htmlFor="contact-first">{t('contacts:dialog.firstName')}</Label>
            <Input
              id="contact-first"
              dir="auto"
              maxLength={MERGE_VALUE_MAX_CHARS}
              value={firstName}
              onChange={(e) => {
                setFirstName(e.target.value)
              }}
            />
          </div>
          <div className="flex flex-col gap-1.5">
            <Label htmlFor="contact-last">{t('contacts:dialog.lastName')}</Label>
            <Input
              id="contact-last"
              dir="auto"
              maxLength={MERGE_VALUE_MAX_CHARS}
              value={lastName}
              onChange={(e) => {
                setLastName(e.target.value)
              }}
            />
          </div>
        </div>
        <div className="flex flex-col gap-1.5">
          <Label htmlFor="contact-locale">{t('contacts:dialog.locale')}</Label>
          <Input
            id="contact-locale"
            dir="ltr"
            placeholder={t('contacts:dialog.localeHint')}
            value={locale}
            onChange={(e) => {
              setLocale(e.target.value)
            }}
          />
        </div>
        <div className="flex flex-col gap-1.5">
          <Label>{t('contacts:dialog.tags')}</Label>
          <TagInput label={t('contacts:dialog.tags')} value={tags} onChange={setTags} />
        </div>
        <fieldset className="flex flex-col gap-2">
          <legend className="mb-1 text-sm font-medium">{t('contacts:dialog.fields')}</legend>
          {rows.map((row, i) => (
            <div key={i} className="flex items-center gap-2">
              <Input
                dir="auto"
                aria-label={t('contacts:dialog.fieldKey')}
                value={row.key}
                onChange={(e) => {
                  setRows(rows.map((r, j) => (j === i ? { ...r, key: e.target.value } : r)))
                }}
              />
              <Input
                dir="auto"
                aria-label={t('contacts:dialog.fieldValue')}
                maxLength={MERGE_VALUE_MAX_CHARS}
                value={row.value}
                onChange={(e) => {
                  setRows(rows.map((r, j) => (j === i ? { ...r, value: e.target.value } : r)))
                }}
              />
              <Button
                variant="outline"
                size="icon"
                aria-label={t('contacts:dialog.removeField', { key: row.key })}
                onClick={() => {
                  setRows(rows.filter((_, j) => j !== i))
                }}
              >
                <X aria-hidden="true" className="size-4" />
              </Button>
            </div>
          ))}
          <Button
            variant="outline"
            size="sm"
            className="self-start"
            onClick={() => {
              setRows([...rows, { key: '', value: '' }])
            }}
          >
            {t('contacts:dialog.addField')}
          </Button>
        </fieldset>
        <div className="grid grid-cols-2 gap-3">
          <div className="flex flex-col gap-1.5">
            <Label htmlFor="contact-source">{t('contacts:dialog.consentSource')}</Label>
            <Input
              id="contact-source"
              dir="auto"
              placeholder={t('contacts:dialog.consentSourceHint')}
              value={source}
              onChange={(e) => {
                setSource(e.target.value)
              }}
            />
          </div>
          <div className="flex flex-col gap-1.5">
            <Label htmlFor="contact-consent-at">{t('contacts:dialog.consentAt')}</Label>
            <Input
              id="contact-consent-at"
              type="date"
              dir="ltr"
              value={consentDay}
              onChange={(e) => {
                setConsentDay(e.target.value)
              }}
            />
          </div>
        </div>
        {contact && (
          <div className="flex flex-col gap-1.5">
            <Label>{t('contacts:dialog.status')}</Label>
            {settable ? (
              <OptionSelect
                aria-label={t('contacts:dialog.status')}
                value={status}
                options={SETTABLE.map((s) => ({ value: s, label: t(`contacts:status.${s}`) }))}
                onChange={(v) => {
                  setStatus(v as ContactStatus)
                }}
              />
            ) : (
              <p className="text-sm text-muted-foreground">
                {t(`contacts:status.${contact.status}`)}. {t('contacts:dialog.statusLocked')}
              </p>
            )}
            {unsubscribing && <p className="text-sm text-muted-foreground">{t('contacts:dialog.unsubscribedNote')}</p>}
          </div>
        )}
        <ErrorText error={error} />
        <DialogFooter>
          <Button variant="outline" onClick={onClose}>
            {t('common:actions.cancel')}
          </Button>
          <Button disabled={save.isPending || !canSave} onClick={submit}>
            {t('contacts:dialog.save')}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
