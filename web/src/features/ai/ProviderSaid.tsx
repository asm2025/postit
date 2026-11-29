import { useTranslation } from 'react-i18next'
import { ErrorText } from '@/components/kit/ErrorText'
import { aiErrorText, providerMessageOf } from './failures'

/**
 * The provider's own words under our sentence, as it wrote them: they name what our reason only
 * classifies (an empty credit balance is just `bad_request` to us), in the provider's language.
 */
export function ProviderSaid({ message }: { message?: string | null }) {
  const { t } = useTranslation('ai')
  if (!message) return null
  return (
    <p className="text-xs text-muted-foreground">
      {t('providerSaid')}{' '}
      <q>
        <bdi dir="auto">{message}</bdi>
      </q>
    </p>
  )
}

/** An AI call's error: our sentence, then the provider's own words when it gave any. */
export function AiErrorText({ error }: { error: unknown }) {
  if (error == null) return null
  return (
    <div className="flex flex-col gap-1">
      <ErrorText error={aiErrorText(error)} />
      <ProviderSaid message={providerMessageOf(error)} />
    </div>
  )
}
