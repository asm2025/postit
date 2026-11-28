import { useId, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Button } from '@/components/ui/button'
import { Textarea } from '@/components/ui/textarea'
import { ProblemList } from './ProblemList'
import type { CreateProviderInput } from './queries'

interface Props {
  /** `clear` empties the pasted entry, which may hold a key, once the provider is added. */
  onSubmit: (body: CreateProviderInput, clear: () => void) => void
  pending: boolean
  /** The error the last attempt ended with; its violations point inside the pasted entry. */
  error: unknown
}

/** Adds a provider from one pasted opencode-shaped entry; the server checks every rule. */
export function CustomProviderForm({ onSubmit, pending, error }: Props) {
  const { t } = useTranslation('ai')
  const id = useId()
  const [text, setText] = useState('')
  const [notJson, setNotJson] = useState(false)
  return (
    <form
      className="flex max-w-2xl flex-col gap-4"
      noValidate
      onSubmit={(e) => {
        e.preventDefault()
        let parsed: unknown
        try {
          parsed = JSON.parse(text)
        } catch {
          setNotJson(true)
          return
        }
        if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
          setNotJson(true)
          return
        }
        setNotJson(false)
        onSubmit({ opencode: parsed as Record<string, never> }, () => {
          setText('')
        })
      }}
    >
      <ProblemList error={error} />
      <div className="flex flex-col gap-1.5">
        <label htmlFor={id} className="text-sm font-medium">
          {t('custom.label')}
        </label>
        <Textarea
          id={id}
          dir="ltr"
          spellCheck={false}
          className="min-h-48 font-mono"
          value={text}
          aria-invalid={notJson || undefined}
          onChange={(e) => {
            setText(e.target.value)
            setNotJson(false)
          }}
        />
        <p className="text-xs text-muted-foreground">{t('custom.help')}</p>
      </div>
      {notJson && (
        <p role="alert" className="text-sm text-destructive">
          {t('custom.notJson')}
        </p>
      )}
      <Button type="submit" className="self-start" disabled={pending || text.trim() === ''}>
        {t('custom.submit')}
      </Button>
    </form>
  )
}
