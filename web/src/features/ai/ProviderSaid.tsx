import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { ErrorText } from '@/components/kit/ErrorText'
import { useClock, useNow } from '@/lib/clock'
import { aiErrorText, providerMessageOf, waitOf } from './failures'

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
  const wait = waitOf(error)
  if (wait !== undefined) return <Waiting error={error} wait={wait} />
  return (
    <div className="flex flex-col gap-1">
      <ErrorText error={aiErrorText(error)} />
      <ProviderSaid message={providerMessageOf(error)} />
    </div>
  )
}

/**
 * A rate limit that names its wait: the seconds count down, and the message goes when they are over.
 * Screen readers hear the sentence once, not every second.
 */
function Waiting({ error, wait }: { error: unknown; wait: number }) {
  const clock = useClock()
  const now = useNow(1000)
  const [from, setFrom] = useState(() => ({ error, at: clock.now() }))
  // Another refusal while this one is shown starts its own wait.
  if (from.error !== error) setFrom({ error, at: clock.now() })
  const left = Math.min(wait, Math.ceil(wait - (now - from.at) / 1000))
  if (left <= 0) return null
  return (
    <div className="flex flex-col gap-1">
      <p role="alert" className="sr-only">
        {aiErrorText(error)}
      </p>
      <p aria-hidden className="text-sm text-destructive">
        {aiErrorText(error, left)}
      </p>
      <ProviderSaid message={providerMessageOf(error)} />
    </div>
  )
}
