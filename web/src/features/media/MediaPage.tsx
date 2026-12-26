import { useRef, useState, type DragEvent } from 'react'
import { useTranslation } from 'react-i18next'
import { ApiError, messageFor } from '@/api/errors'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { EmptyState } from '@/components/kit/EmptyState'
import { ErrorText } from '@/components/kit/ErrorText'
import { FactList } from '@/components/kit/FactList'
import { MediaThumb } from '@/components/kit/MediaThumb'
import { PageHeader } from '@/components/kit/PageHeader'
import { ProgressBar } from '@/components/kit/ProgressBar'
import { TablePagination } from '@/components/kit/TablePagination'
import { UploadProgress } from '@/components/kit/UploadProgress'
import { Button } from '@/components/ui/button'
import { Sheet, SheetContent, SheetDescription, SheetHeader, SheetTitle } from '@/components/ui/sheet'
import { useFormat } from '@/i18n/useFormat'
import { useListParams } from '@/lib/listParams'
import { cn } from '@/lib/utils'
import { useAccess } from '@/workspace/useAccess'
import { useDeleteMedia, useMediaList, useMediaUsage, type Media } from './queries'
import { useUploadQueue, type UploadItem } from './uploadQueue'
import { storedSessions, type StoredUpload } from './uploadStore'

const ACCEPT = 'image/*,video/*'

const isStoredFile = (file: File, stored: StoredUpload) =>
  file.name === stored.name && file.size === stored.size && file.lastModified === stored.lastModified
const sameFile = (item: UploadItem, stored: StoredUpload) => isStoredFile(item.file, stored)

/** The workspace's pictures and videos: upload (resumable), browse, inspect, delete. */
export function MediaPage() {
  const { t } = useTranslation(['media', 'common'])
  const { bytes, number, dateTime } = useFormat()
  const access = useAccess()
  const canEdit = access.atLeast('edit')
  const list = useListParams()
  const media = useMediaList(list.page, list.pageSize)
  const usage = useMediaUsage()
  const queue = useUploadQueue()
  const [open, setOpen] = useState<Media | null>(null)
  const [confirming, setConfirming] = useState(false)
  const [deleteError, setDeleteError] = useState<string | null>(null)
  const [dragging, setDragging] = useState(false)
  // The unfinished upload whose continue input got another file: it says so instead of starting a new upload.
  const [notSame, setNotSame] = useState<string | null>(null)
  const input = useRef<HTMLInputElement>(null)
  const remove = useDeleteMedia()

  const stored = new Map(storedSessions(queue.activeOwner).map((u) => [u.sessionId, u]))
  const pick = (files: FileList | File[] | null) => {
    const picked = Array.from(files ?? [])
    if (picked.length > 0) queue.add(picked)
  }
  const onDrop = (e: DragEvent) => {
    e.preventDefault()
    setDragging(false)
    if (canEdit) pick(e.dataTransfer.files)
  }

  const rows = media.data?.data ?? []
  const used = usage.data?.used_bytes ?? 0
  const quota = usage.data?.quota_bytes ?? 0

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={t('media:title')}>
        {canEdit && (
          <div className="flex flex-wrap items-center gap-2">
            <Button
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
              accept={ACCEPT}
              className="sr-only"
              tabIndex={-1}
              aria-label={t('media:upload')}
              onChange={(e) => {
                pick(e.target.files)
                e.target.value = ''
              }}
            />
          </div>
        )}
      </PageHeader>

      {usage.data && (
        <section aria-label={t('media:usageLabel')} className="flex max-w-md flex-col gap-1.5">
          {quota > 0 && <ProgressBar value={used} max={quota} label={t('media:usageLabel')} />}
          <p className="text-sm text-muted-foreground">
            {quota > 0
              ? t('media:usage', { used: bytes(used), quota: bytes(quota) })
              : t('media:usageUnlimited', { used: bytes(used) })}
          </p>
        </section>
      )}

      {canEdit && (
        <>
          <div
            role="group"
            aria-label={t('media:dropZone')}
            onDragOver={(e) => {
              e.preventDefault()
              setDragging(true)
            }}
            onDragLeave={() => {
              setDragging(false)
            }}
            onDrop={onDrop}
            className={cn(
              'rounded-xl border border-dashed px-4 py-6 text-center text-sm text-muted-foreground',
              dragging ? 'border-pink bg-raised' : 'border-line',
            )}
          >
            {dragging ? t('media:dropActive') : t('media:dropHere')}
          </div>
          <p className="text-sm text-muted-foreground">{t('media:hiddenData')}</p>
        </>
      )}

      <UploadProgress
        items={queue.items}
        activeOwner={queue.activeOwner}
        onRetry={queue.retry}
        onCancel={(id) => void queue.cancel(id)}
      />

      {media.isError && <ErrorText error={media.error} />}
      {media.data && rows.length === 0 && <EmptyState>{t('media:empty')}</EmptyState>}
      {rows.length > 0 && (
        <ul className="grid grid-cols-[repeat(auto-fill,minmax(10rem,1fr))] gap-4">
          {rows.map((m) => {
            const session = m.status === 'uploading' ? stored.get(m.id) : undefined
            const running = session !== undefined && queue.items.some((i) => i.state !== 'done' && sameFile(i, session))
            return (
              <li key={m.id}>
                <MediaThumb
                  media={m}
                  size="md"
                  onClick={() => {
                    setDeleteError(null)
                    setOpen(m)
                  }}
                >
                  {session && !running && canEdit && (
                    <div className="flex flex-col gap-1.5 text-xs">
                      <span>{t('media:resume')}</span>
                      <label className="inline-flex w-fit cursor-pointer items-center rounded-md border border-line px-2.5 py-1 font-medium hover:bg-raised focus-within:outline-2 focus-within:outline-pink">
                        {t('media:upload')}
                        <input
                          type="file"
                          accept={ACCEPT}
                          className="sr-only"
                          aria-label={t('media:resumeFile', { name: session.name })}
                          onChange={(e) => {
                            const file = e.target.files?.[0]
                            e.target.value = ''
                            if (!file) return
                            if (isStoredFile(file, session)) {
                              setNotSame(null)
                              pick([file])
                            } else {
                              setNotSame(m.id)
                            }
                          }}
                        />
                      </label>
                      {notSame === m.id && (
                        <span role="alert" className="text-destructive">
                          {t('media:notSameFile', { name: session.name, size: bytes(session.size) })}
                        </span>
                      )}
                    </div>
                  )}
                </MediaThumb>
              </li>
            )
          })}
        </ul>
      )}
      {media.data && media.data.total > 0 && <TablePagination {...list.paging(media.data.total)} />}

      <Sheet
        open={open !== null}
        onOpenChange={(o) => {
          if (!o) setOpen(null)
        }}
      >
        <SheetContent>
          {open && (
            <>
              <SheetHeader>
                <SheetTitle>{t('media:detail.title')}</SheetTitle>
                <SheetDescription asChild>
                  <span dir="auto">{open.original_filename ?? ''}</span>
                </SheetDescription>
              </SheetHeader>
              <div className="flex flex-col gap-4 px-4">
                <MediaThumb media={open} size="lg" />
                <FactList
                  facts={[
                    [t('media:detail.kind'), t(`media:kind.${open.kind}`)],
                    [t('media:detail.status'), t(`media:status.${open.status}`)],
                    [t('media:detail.size'), bytes(open.bytes)],
                    ...(open.width != null && open.height != null
                      ? ([[t('media:detail.dimensions'), `${number(open.width)} × ${number(open.height)}`]] as const)
                      : []),
                    ...(open.duration_ms != null
                      ? ([[t('media:detail.duration'), `${number(Math.round(open.duration_ms / 1000))} s`]] as const)
                      : []),
                    [
                      t('media:detail.fileName'),
                      <bdi key="n" dir="auto">
                        {open.original_filename ?? '—'}
                      </bdi>,
                    ],
                    [t('media:detail.created'), dateTime(open.created_at)],
                  ]}
                />
                <ErrorText error={deleteError} />
                {canEdit && (
                  <Button
                    variant="destructive"
                    className="w-fit"
                    onClick={() => {
                      setConfirming(true)
                    }}
                  >
                    {t('media:delete.button')}
                  </Button>
                )}
              </div>
            </>
          )}
        </SheetContent>
      </Sheet>

      <ConfirmDialog
        open={confirming}
        title={t('media:delete.title')}
        description={t('media:delete.body')}
        confirmLabel={t('media:delete.button')}
        destructive
        busy={remove.isPending}
        onCancel={() => {
          setConfirming(false)
        }}
        onConfirm={() => {
          if (!open) return
          remove.mutate(open.id, {
            onSuccess: () => {
              setConfirming(false)
              setOpen(null)
            },
            onError: (error) => {
              setConfirming(false)
              setDeleteError(
                error instanceof ApiError && error.code === 'media_in_use'
                  ? t('media:delete.inUse')
                  : messageFor(error),
              )
            },
          })
        }}
      />
    </div>
  )
}
