import { useTranslation } from 'react-i18next'
import { ErrorText } from '@/components/kit/ErrorText'
import { Button } from '@/components/ui/button'
import { useClock } from '@/lib/clock'
import { useExportContacts } from './queries'

/** Downloads the owner's contacts (one list's, with `listId`) as `contacts-YYYY-MM-DD.csv`. */
export function ExportButton({ listId }: { listId?: string }) {
  const { t } = useTranslation('contacts')
  const clock = useClock()
  const exporter = useExportContacts()
  return (
    <div className="flex flex-col items-start gap-1">
      <Button
        variant="outline"
        disabled={exporter.isPending}
        onClick={() => {
          exporter.mutate({ listId, date: new Date(clock.now()).toISOString().slice(0, 10) })
        }}
      >
        {exporter.isPending ? t('exporting') : t('export')}
      </Button>
      <p className="max-w-xs text-xs text-muted-foreground">{t('exportHint')}</p>
      <ErrorText error={exporter.error} />
    </div>
  )
}
