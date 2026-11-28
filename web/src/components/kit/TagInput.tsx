import { X } from 'lucide-react'
import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Input } from '@/components/ui/input'

interface Props {
  value: readonly string[]
  onChange: (value: string[]) => void
  /** Names the field for screen readers. */
  label: string
  disabled?: boolean
  /** Removes a leading `#` from what is typed (hashtags). */
  hashtags?: boolean
  maxLength?: number
}

/** Words or tags as removable chips: Enter or a comma adds what is typed, a duplicate is ignored. */
export function TagInput({ value, onChange, label, disabled, hashtags, maxLength = 100 }: Props) {
  const { t } = useTranslation()
  const [draft, setDraft] = useState('')

  const add = (words: string[]) => {
    const next = [...value]
    for (const raw of words) {
      const word = (hashtags ? raw.replace(/^#+/, '') : raw).trim()
      if (word !== '' && !next.some((v) => v.toLowerCase() === word.toLowerCase())) next.push(word)
    }
    if (next.length !== value.length) onChange(next)
  }
  const commit = () => {
    add([draft])
    setDraft('')
  }

  return (
    <div className="flex flex-col gap-2">
      {value.length > 0 && (
        <ul className="flex flex-wrap gap-1.5">
          {value.map((word) => (
            <li
              key={word}
              className="inline-flex items-center gap-1 rounded-full border border-line bg-raised ps-2.5 pe-1 text-sm"
            >
              <bdi dir="auto">
                {hashtags ? '#' : ''}
                {word}
              </bdi>
              {!disabled && (
                <button
                  type="button"
                  aria-label={t('tagInput.remove', { tag: word })}
                  className="rounded-full p-1 hover:bg-line"
                  onClick={() => {
                    onChange(value.filter((v) => v !== word))
                  }}
                >
                  <X aria-hidden="true" className="size-3" />
                </button>
              )}
            </li>
          ))}
        </ul>
      )}
      <Input
        dir="auto"
        aria-label={label}
        disabled={disabled}
        maxLength={maxLength}
        placeholder={t('tagInput.hint')}
        value={draft}
        onChange={(e) => {
          const parts = e.target.value.split(',')
          // A comma ends a word: everything before the last one is committed, the rest stays typed.
          const rest = parts.pop() ?? ''
          if (parts.length > 0) add(parts)
          setDraft(rest)
        }}
        onKeyDown={(e) => {
          if (e.key === 'Enter') {
            e.preventDefault()
            commit()
          }
        }}
        onBlur={commit}
      />
    </div>
  )
}
