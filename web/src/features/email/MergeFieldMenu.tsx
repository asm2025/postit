import { useId, useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Popover, PopoverContent, PopoverTrigger } from '@/components/ui/popover'
import { useContacts } from '@/features/contacts/queries'

const STANDARD = ['first_name', 'last_name', 'email'] as const

/** A field name a merge tag can hold: no braces, no `|`, not blank. */
const usable = (name: string) => name.trim() !== '' && !/[{}|]/.test(name)

/**
 * The merge fields to put in a text: the contact's names and address, and the custom fields seen on the workspace's
 * contacts (the first page), each with an optional fallback for contacts who have no value.
 */
export function MergeFieldMenu({ onInsert }: { onInsert: (field: string, fallback: string) => void }) {
  const { t } = useTranslation('email')
  const id = useId()
  const [open, setOpen] = useState(false)
  const [fallback, setFallback] = useState('')
  const contacts = useContacts({ page: 1, pageSize: 100 })
  const custom = useMemo(() => {
    const names = new Set<string>()
    for (const c of contacts.data?.data ?? []) for (const name of Object.keys(c.fields)) names.add(name)
    return [...names]
      .filter((n) => usable(n) && !(STANDARD as readonly string[]).includes(n))
      .sort((a, b) => a.localeCompare(b))
  }, [contacts.data])

  const insert = (field: string) => {
    onInsert(field, fallback)
    setOpen(false)
    setFallback('')
  }
  const fieldButton = (field: string, label: string, code?: boolean) => (
    <li key={field}>
      <Button
        type="button"
        variant="ghost"
        size="sm"
        className="w-full justify-start"
        onClick={() => {
          insert(field)
        }}
      >
        {code ? <bdi dir="auto">{label}</bdi> : label}
      </Button>
    </li>
  )

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger asChild>
        <Button type="button" variant="outline" size="sm">
          {t('merge.button')}
        </Button>
      </PopoverTrigger>
      <PopoverContent align="start" className="flex flex-col gap-3">
        <div className="flex flex-col gap-1.5">
          <Label htmlFor={`${id}-fallback`}>{t('merge.fallback')}</Label>
          <Input
            id={`${id}-fallback`}
            dir="auto"
            placeholder={t('merge.fallbackPlaceholder')}
            aria-describedby={`${id}-help`}
            value={fallback}
            onChange={(e) => {
              setFallback(e.target.value)
            }}
          />
          <p id={`${id}-help`} className="text-xs text-muted-foreground">
            {t('merge.fallbackHelp')}
          </p>
        </div>
        <section aria-labelledby={`${id}-standard`} className="flex flex-col gap-1">
          <h4 id={`${id}-standard`} className="text-xs font-semibold text-muted-foreground">
            {t('merge.standard')}
          </h4>
          <ul>{STANDARD.map((field) => fieldButton(field, t(`merge.${field}`)))}</ul>
        </section>
        {custom.length > 0 && (
          <section aria-labelledby={`${id}-custom`} className="flex flex-col gap-1">
            <h4 id={`${id}-custom`} className="text-xs font-semibold text-muted-foreground">
              {t('merge.custom')}
            </h4>
            <ul>{custom.map((field) => fieldButton(field, field, true))}</ul>
          </section>
        )}
      </PopoverContent>
    </Popover>
  )
}
