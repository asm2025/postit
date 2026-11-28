import { useTranslation } from 'react-i18next'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { useCampaigns } from './queries'

interface Props {
  value: string | null
  onChange: (id: string | null) => void
  /** Offers "No campaign" as the empty choice. */
  allowNone?: boolean
  disabled?: boolean
  /** Names the control when no visible label does. */
  'aria-label'?: string
}

/** A campaign picked from the workspace's active ones; an archived one shows only while it is the current value. */
export function CampaignSelect({ value, onChange, allowNone = true, disabled, 'aria-label': ariaLabel }: Props) {
  const { t } = useTranslation('campaigns')
  const campaigns = useCampaigns({ includeArchived: true, page: 1, pageSize: 100 })
  const options = (campaigns.data?.data ?? [])
    .filter((c) => !c.archived || c.id === value)
    .map((c) => ({ value: c.id, label: c.name }))
  return (
    <OptionSelect
      aria-label={ariaLabel ?? t('select.label')}
      value={value ?? ''}
      options={options}
      anyLabel={allowNone ? t('select.none') : undefined}
      disabled={disabled}
      onChange={(v) => {
        onChange(v === '' ? null : v)
      }}
    />
  )
}
