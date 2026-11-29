import { useTranslation } from 'react-i18next'
import { Badge } from '@/components/ui/badge'
import { EmptyState } from '@/components/kit/EmptyState'
import { failureText } from './failures'
import { ProviderSaid } from './ProviderSaid'
import { splitModels } from './models'
import type { AiModel, AiModelList } from './queries'

function Models({ title, models }: { title: string; models: AiModel[] }) {
  const { t } = useTranslation('ai')
  if (models.length === 0) return null
  return (
    <section className="flex flex-col gap-1.5">
      <h3 className="text-sm font-semibold">{title}</h3>
      <ul aria-label={title} className="flex flex-col divide-y rounded-lg border text-sm">
        {models.map((m) => (
          <li key={m.id} className="flex flex-wrap items-center gap-x-3 gap-y-1 px-3 py-2">
            <span dir="ltr" className="font-mono">
              {m.id}
            </span>
            <span className="text-xs text-muted-foreground">{t(`models.source.${m.source}`)}</span>
            {m.images && <Badge variant="secondary">{t('models.images')}</Badge>}
          </li>
        ))}
      </ul>
    </section>
  )
}

/**
 * A provider's models: the ones that look like writing models first, then the rest under a
 * warning. Nothing is hidden, because `kind` is only a guess from the ID. A failed live list shows
 * why above the configured models.
 */
export function ModelList({ list }: { list: AiModelList }) {
  const { t } = useTranslation('ai')
  const { text, other } = splitModels(list.models)
  return (
    <div className="flex flex-col gap-3">
      {list.remote_error && (
        <p role="status" className="text-sm text-destructive">
          <span>{failureText(list.remote_error, {})}</span> <span>{t('models.remoteError')}</span>
        </p>
      )}
      {list.remote_error && <ProviderSaid message={list.remote_message} />}
      {list.models.length === 0 && <EmptyState>{t('models.none')}</EmptyState>}
      <Models title={t('models.text')} models={text} />
      <Models title={t('models.other')} models={other} />
    </div>
  )
}
