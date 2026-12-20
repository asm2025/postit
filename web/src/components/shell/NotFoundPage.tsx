import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { PageHeader } from '@/components/kit/PageHeader'
import { Button } from '@/components/ui/button'

/** Any address inside the app that names no page: says so in words and offers the way home. */
export function NotFoundPage() {
  const { t } = useTranslation('common')
  return (
    <div className="space-y-4">
      <PageHeader title={t('notFound.title')} />
      <p className="text-muted-foreground">{t('notFound.body')}</p>
      <Button asChild variant="outline">
        <Link to="/">{t('notFound.home')}</Link>
      </Button>
    </div>
  )
}
