import { useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { ErrorText } from '@/components/kit/ErrorText'
import { EmptyState } from '@/components/kit/EmptyState'
import { MediaThumb } from '@/components/kit/MediaThumb'
import { TablePagination } from '@/components/kit/TablePagination'
import { UploadProgress } from '@/components/kit/UploadProgress'
import { Button } from '@/components/ui/button'
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog'
import { useFormat } from '@/i18n/useFormat'
import { useAccess } from '@/workspace/useAccess'
import { useMediaList, type Media } from './queries'
import { useUploadQueue } from './uploadQueue'

const PAGE_SIZE = 24

interface Props {
  open: boolean
  onOpenChange: (open: boolean) => void
  /** The files already chosen, in order. */
  selected: string[]
  /** Called with the chosen file IDs in the order they were picked. */
  onConfirm: (ids: string[]) => void
  kinds?: Media['kind'][]
}

/** The media grid in a dialog: pick several files, in order, or upload a new one first. */
export function MediaPicker({ open, onOpenChange, selected, onConfirm, kinds }: Props) {
  const { t } = useTranslation(['media', 'common'])
  const { number } = useFormat()
  const canEdit = useAccess().atLeast('edit')
  const [page, setPage] = useState(1)
  const media = useMediaList(page, PAGE_SIZE)
  const queue = useUploadQueue()
  const [chosen, setChosen] = useState<string[]>(selected)
  const input = useRef<HTMLInputElement>(null)

  const rows = (media.data?.data ?? []).filter((m) => m.status === 'ready' && (!kinds || kinds.includes(m.kind)))
  const toggle = (id: string) => {
    setChosen((now) => (now.includes(id) ? now.filter((x) => x !== id) : [...now, id]))
  }

  return (
    <Dialog
      open={open}
      onOpenChange={(o) => {
        if (o) setChosen(selected)
        onOpenChange(o)
      }}
    >
      <DialogContent className="max-w-3xl">
        <DialogHeader>
          <DialogTitle>{t('media:picker.title')}</DialogTitle>
          <DialogDescription>{t('media:picker.description')}</DialogDescription>
        </DialogHeader>
        {canEdit && (
          <div>
            <Button
              variant="outline"
              onClick={() => {
                input.current?.click()
              }}
            >
              {t('media:upload')}
            </Button>
            <input
              ref={input}
              type="file"
              multiple
              accept="image/*,video/*"
              className="sr-only"
              tabIndex={-1}
              aria-label={t('media:upload')}
              onChange={(e) => {
                const picked = Array.from(e.target.files ?? [])
                if (picked.length > 0) queue.add(picked)
                e.target.value = ''
              }}
            />
          </div>
        )}
        <UploadProgress
          items={queue.items}
          activeOwner={queue.activeOwner}
          onRetry={queue.retry}
          onCancel={(id) => void queue.cancel(id)}
        />
        {media.isError && <ErrorText error={media.error} />}
        {media.data && rows.length === 0 && <EmptyState>{t('media:picker.none')}</EmptyState>}
        {rows.length > 0 && (
          <ul className="grid max-h-[50vh] grid-cols-[repeat(auto-fill,minmax(7rem,1fr))] gap-3 overflow-y-auto">
            {rows.map((m) => {
              const position = chosen.indexOf(m.id)
              return (
                <li key={m.id} className="relative">
                  <MediaThumb
                    media={m}
                    size="md"
                    selected={position >= 0}
                    onClick={() => {
                      toggle(m.id)
                    }}
                  />
                  {position >= 0 && (
                    <span
                      aria-label={t('media:picker.order', { n: position + 1 })}
                      className="absolute end-1.5 top-1.5 flex size-6 items-center justify-center rounded-full bg-pink text-xs font-bold text-white"
                    >
                      {number(position + 1)}
                    </span>
                  )}
                </li>
              )
            })}
          </ul>
        )}
        {media.data && media.data.total > PAGE_SIZE && (
          <TablePagination page={page} pageSize={PAGE_SIZE} total={media.data.total} onPageChange={setPage} />
        )}
        <DialogFooter>
          <Button
            variant="outline"
            onClick={() => {
              onOpenChange(false)
            }}
          >
            {t('common:actions.cancel')}
          </Button>
          <Button
            onClick={() => {
              onConfirm(chosen)
              onOpenChange(false)
            }}
          >
            {t('media:picker.confirm', { count: chosen.length })}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
