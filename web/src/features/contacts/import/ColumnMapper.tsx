import { Plus, X } from 'lucide-react'
import { useId } from 'react'
import { useTranslation } from 'react-i18next'
import { OptionSelect, type Option } from '@/components/kit/OptionSelect'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { mappedHeaders, REQUIRED_FIELDS, SINGLE_FIELDS, type ColumnMap, type SingleField } from './columnMap'
import { unescapeHeader } from './csvPreview'

interface Props {
  headers: readonly string[]
  value: ColumnMap
  onChange: (next: ColumnMap) => void
}

/** One select per contact field over the file's headers, then rows that map a header to a custom merge field. */
export function ColumnMapper({ headers, value, onChange }: Props) {
  const { t } = useTranslation('contacts')
  const ids = useId()
  // The server reads `'=x` and `=x` as one name, and a blank name matches nothing: one option per usable name.
  const options: Option[] = []
  const seen = new Set<string>()
  for (const header of headers) {
    const name = unescapeHeader(header)
    if (header === '' || seen.has(name)) continue
    seen.add(name)
    options.push({ value: header, label: header })
  }
  const fields = Object.entries(value.fields ?? {})
  const setField = (field: SingleField, header: string) => {
    onChange({ ...value, [field]: REQUIRED_FIELDS.includes(field) ? header : header || null })
  }
  const setFields = (next: [string, string][]) => {
    onChange({ ...value, fields: Object.fromEntries(next) })
  }
  const free = options.find((o) => !mappedHeaders(value).includes(o.value))

  return (
    <div className="flex flex-col gap-4">
      <div className="grid gap-x-6 gap-y-4 sm:grid-cols-2">
        {SINGLE_FIELDS.map((field) => {
          const required = REQUIRED_FIELDS.includes(field)
          const label = t(`import.map.${field}`)
          const hint = field === 'tags' || field === 'consent_at' ? t(`import.map.${field}Hint`) : null
          const current = value[field] ?? ''
          return (
            <div key={field} className="flex flex-col gap-1 text-sm">
              <span id={`${ids}-${field}`}>
                {label}
                {required && <span className="text-muted-foreground"> {t('import.map.required')}</span>}
              </span>
              <OptionSelect
                aria-label={required ? `${label} ${t('import.map.required')}` : label}
                value={current}
                anyLabel={required ? t('import.map.choose') : t('import.map.skip')}
                options={options}
                onChange={(header) => {
                  setField(field, header)
                }}
              />
              {hint && <span className="text-muted-foreground">{hint}</span>}
            </div>
          )
        })}
      </div>
      <fieldset className="flex flex-col gap-3">
        <legend className="text-sm font-medium">{t('import.map.customTitle')}</legend>
        <p className="text-sm text-muted-foreground">{t('import.map.customHint')}</p>
        {fields.map(([header, name], i) => {
          const n = String(i + 1)
          return (
            <div key={header} className="flex flex-wrap items-center gap-2">
              <OptionSelect
                aria-label={t('import.map.customColumn', { n })}
                value={header}
                options={options}
                onChange={(next) => {
                  if (next === '' || (next !== header && next in (value.fields ?? {}))) return
                  setFields(fields.map(([h, nm]) => (h === header ? [next, nm] : [h, nm])))
                }}
              />
              <Input
                dir="auto"
                className="w-48"
                maxLength={100}
                aria-label={t('import.map.customName', { n })}
                value={name}
                onChange={(e) => {
                  setFields(fields.map(([h, nm]) => (h === header ? [h, e.target.value] : [h, nm])))
                }}
              />
              <Button
                variant="ghost"
                size="icon"
                aria-label={t('import.map.customRemove', { n })}
                onClick={() => {
                  setFields(fields.filter(([h]) => h !== header))
                }}
              >
                <X aria-hidden="true" />
              </Button>
            </div>
          )
        })}
        <div>
          <Button
            variant="outline"
            size="sm"
            disabled={!free}
            onClick={() => {
              if (free) setFields([...fields, [free.value, free.value]])
            }}
          >
            <Plus aria-hidden="true" />
            {t('import.map.customAdd')}
          </Button>
        </div>
      </fieldset>
    </div>
  )
}
