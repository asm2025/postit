import { Eye, EyeOff } from 'lucide-react'
import { useState, type ComponentProps } from 'react'
import { useTranslation } from 'react-i18next'
import { Input } from '@/components/ui/input'

/**
 * A password-style input that is never filled from outside, with a button to see what was typed.
 * The value lives in the caller's state only; nothing here stores or reports it.
 */
export function SecretInput({
  value,
  onChange,
  ...rest
}: { value: string; onChange: (value: string) => void } & Omit<ComponentProps<'input'>, 'value' | 'onChange'>) {
  const { t } = useTranslation()
  const [shown, setShown] = useState(false)
  const Icon = shown ? EyeOff : Eye
  return (
    <div className="relative">
      <Input
        {...rest}
        type={shown ? 'text' : 'password'}
        autoComplete="off"
        value={value}
        className="pe-11"
        dir="ltr"
        onChange={(e) => {
          onChange(e.target.value)
        }}
      />
      <button
        type="button"
        aria-label={shown ? t('schema.hide') : t('schema.show')}
        aria-pressed={shown}
        disabled={rest.disabled}
        onClick={() => {
          setShown((s) => !s)
        }}
        className="absolute inset-y-0 end-0 flex size-11 cursor-pointer items-center justify-center text-muted-foreground"
      >
        <Icon className="size-4" aria-hidden="true" />
      </button>
    </div>
  )
}
