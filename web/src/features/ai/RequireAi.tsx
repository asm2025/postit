import { useTranslation } from 'react-i18next'
import { Link, Outlet } from 'react-router'
import { EmptyState } from '@/components/kit/EmptyState'
import { Button } from '@/components/ui/button'
import { ErrorText } from '@/components/kit/ErrorText'
import { aiErrorText } from './failures'
import { useAiAvailable, useAiPresets } from './queries'

/**
 * A route element for the `/ai` pages. A server built without AI answers every `/ai` route with
 * 404, so while that is known the pages are not found; while it is not yet known nothing renders.
 * Any other failure (the server down, the network gone) says so and offers to try again.
 */
export function RequireAi() {
  const { t } = useTranslation(['ai', 'common'])
  const available = useAiAvailable()
  const presets = useAiPresets()
  if (available === undefined && presets.isError && !presets.isFetching) {
    return (
      <div className="flex flex-col items-start gap-3">
        <ErrorText error={aiErrorText(presets.error)} />
        <Button variant="outline" onClick={() => void presets.refetch()}>
          {t('common:actions.retry')}
        </Button>
      </div>
    )
  }
  if (available === undefined) return <p className="text-muted-foreground">{t('common:loading')}</p>
  if (!available) {
    return (
      <div className="flex flex-col items-start gap-3">
        <EmptyState>{t('ai:notAvailable')}</EmptyState>
        <Button asChild variant="outline">
          <Link to="/">{t('ai:home')}</Link>
        </Button>
      </div>
    )
  }
  return <Outlet />
}
