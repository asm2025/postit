import { useTranslation } from 'react-i18next'
import { failureText } from './failures'
import { ProviderSaid } from './ProviderSaid'
import type { AiTestResult } from './queries'

/** How a provider's connection test ended: that it answered, or why not in our words and the provider's own. */
export function TestResultLine({ result }: { result: AiTestResult }) {
  const { t } = useTranslation('ai')
  if (result.ok) {
    return (
      <p role="status" className="text-sm">
        {result.models_found != null
          ? t('provider.testOkModels', { count: result.models_found })
          : t('provider.testOk')}
      </p>
    )
  }
  return (
    <div className="flex flex-col gap-1">
      <p role="status" className="text-sm text-destructive">
        {result.reason ? failureText(result.reason, {}) : t('provider.testFailed')}
      </p>
      <ProviderSaid message={result.provider_message} />
    </div>
  )
}
