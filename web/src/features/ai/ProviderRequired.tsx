import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { Button } from '@/components/ui/button'

/** What to tell someone who cannot write because no provider is set up: the owner can fix it, a delegate cannot. */
export function ProviderRequired({ own }: { own: boolean }) {
  const { t } = useTranslation('ai')
  return own ? (
    <p role="alert" className="flex flex-wrap items-center gap-2 text-sm">
      {t('panel.required.ownerHelp')}
      <Button asChild size="sm">
        <Link to="/ai/new">{t('panel.required.owner')}</Link>
      </Button>
    </p>
  ) : (
    <p role="alert" className="text-sm">
      {t('panel.required.delegate')}
    </p>
  )
}
