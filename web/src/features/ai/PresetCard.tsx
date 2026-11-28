import { ExternalLink } from 'lucide-react'
import { useTranslation } from 'react-i18next'
import { Button } from '@/components/ui/button'
import type { AiPreset } from './queries'

/** One provider to start from: what it is, where to get its key, and a button to choose it. */
export function PresetCard({ preset, onChoose }: { preset: AiPreset; onChoose: () => void }) {
  const { t } = useTranslation('ai')
  return (
    <li className="flex flex-col gap-2 rounded-xl border p-4">
      <div className="flex flex-col gap-0.5">
        <h3 className="text-base font-semibold">
          <bdi dir="auto">{preset.name}</bdi>
        </h3>
        <p className="flex flex-wrap gap-x-2 text-xs text-muted-foreground">
          <bdi dir="ltr">{preset.protocol}</bdi>
          {preset.local && <span>{t('add.localNote')}</span>}
        </p>
      </div>
      {preset.subscription_note && <p className="text-sm text-muted-foreground">{t('add.subscription')}</p>}
      <div className="mt-auto flex flex-wrap items-center justify-between gap-2 pt-1">
        <a
          className="inline-flex items-center gap-1 text-sm underline"
          href={preset.guide_url}
          target="_blank"
          rel="noopener noreferrer"
        >
          {t('add.getKey')}
          <ExternalLink className="size-3.5" aria-hidden="true" />
        </a>
        <Button size="sm" onClick={onChoose}>
          {t('add.choose', { name: preset.name })}
        </Button>
      </div>
    </li>
  )
}
