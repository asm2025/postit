import { useTranslation } from 'react-i18next'
import { Button } from '@/components/ui/button'
import type { UploadItem } from '@/features/media/uploadQueue'
import { ProgressBar } from './ProgressBar'

interface Props {
  items: readonly UploadItem[]
  /** The workspace the tab is in: a file of another workspace cannot be resumed from here. */
  activeOwner: string | null
  onRetry: (id: string) => void
  onCancel: (id: string) => void
}

/** One row per file in the upload queue: its name, how far it got, and what the user can do about it. */
export function UploadProgress({ items, activeOwner, onRetry, onCancel }: Props) {
  const { t } = useTranslation('media')
  if (items.length === 0) return null
  return (
    <ul aria-label={t('uploading')} className="flex flex-col gap-3">
      {items.map((item) => {
        const resumable = item.state === 'stalled' || item.state === 'failed'
        const elsewhere = item.owner !== activeOwner
        return (
          <li key={item.id} className="flex flex-col gap-1.5 rounded-xl border border-line px-3 py-2">
            <div className="flex items-center gap-3">
              <span className="min-w-0 flex-1 truncate text-sm font-medium">
                <bdi dir="auto">{item.file.name}</bdi>
              </span>
              <span className="text-xs text-muted-foreground">{t(`queue.${item.state}`)}</span>
              {resumable && (
                <Button
                  size="sm"
                  variant="outline"
                  disabled={elsewhere}
                  onClick={() => {
                    onRetry(item.id)
                  }}
                >
                  {t('queue.retry')}
                </Button>
              )}
              {item.state !== 'done' && (
                <Button
                  size="sm"
                  variant="ghost"
                  onClick={() => {
                    onCancel(item.id)
                  }}
                >
                  {t('queue.cancel')}
                </Button>
              )}
            </div>
            <ProgressBar
              value={item.state === 'done' ? item.total : item.sent}
              max={item.total}
              label={t('queue.progress', { name: item.file.name })}
            />
            {resumable && elsewhere && <p className="text-xs text-muted-foreground">{t('queue.switchBack')}</p>}
          </li>
        )
      })}
    </ul>
  )
}
