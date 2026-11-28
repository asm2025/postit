import { useId } from 'react'
import { useTranslation } from 'react-i18next'
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group'

/** The eight colors a campaign can take, stored as `#RRGGBB`. */
export const SWATCHES = [
  { id: 'red', hex: '#E5484D' },
  { id: 'orange', hex: '#F76B15' },
  { id: 'amber', hex: '#FFB224' },
  { id: 'green', hex: '#30A46C' },
  { id: 'teal', hex: '#12A594' },
  { id: 'blue', hex: '#0091FF' },
  { id: 'violet', hex: '#6E56CF' },
  { id: 'pink', hex: '#D6409F' },
] as const

const NONE = 'none'

interface Props {
  value: string | null
  onChange: (value: string | null) => void
  /** Names the group for screen readers. */
  label: string
}

/** Eight swatches and "None" as one radio group: arrow keys move, Space picks. */
export function ColorSwatchPicker({ value, onChange, label }: Props) {
  const { t } = useTranslation()
  const prefix = useId()
  return (
    <RadioGroup
      aria-label={label}
      value={value?.toUpperCase() ?? NONE}
      onValueChange={(v) => {
        onChange(v === NONE ? null : v)
      }}
      className="flex flex-wrap items-center gap-2"
    >
      {SWATCHES.map(({ id, hex }) => (
        <RadioGroupItem
          key={id}
          value={hex}
          id={`${prefix}-${id}`}
          aria-label={t(`colors.${id}`)}
          className="size-7 border-2 border-transparent data-[state=checked]:border-foreground data-[state=checked]:ring-2 data-[state=checked]:ring-background"
          style={{ backgroundColor: hex }}
        />
      ))}
      <label className="flex items-center gap-1.5 text-sm">
        <RadioGroupItem value={NONE} id={`${prefix}-none`} />
        {t('colors.none')}
      </label>
    </RadioGroup>
  )
}
