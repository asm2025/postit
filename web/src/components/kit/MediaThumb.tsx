import { Film, ImageIcon } from 'lucide-react'
import type { ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { Badge } from '@/components/ui/badge'
import { useViewUrls, type Media } from '@/features/media/queries'
import { cn } from '@/lib/utils'

type Size = 'sm' | 'md' | 'lg'

const SIZE: Record<Size, string> = { sm: 'w-24', md: 'w-40', lg: 'w-56' }

/** `m:ss` (or `h:mm:ss`) for a duration in milliseconds. */
function clock(ms: number): string {
  const total = Math.round(ms / 1000)
  const s = total % 60
  const m = Math.floor(total / 60) % 60
  const h = Math.floor(total / 3600)
  const two = (n: number) => String(n).padStart(2, '0')
  return h > 0 ? `${String(h)}:${two(m)}:${two(s)}` : `${String(m)}:${two(s)}`
}

interface Props {
  media: Media
  size?: Size
  selected?: boolean
  onClick?: () => void
  /** Under the thumbnail: a hint or an action that belongs to this file. */
  children?: ReactNode
}

/**
 * One file as a square tile: its thumbnail (from a signed URL), a badge while it is not ready, the length of a
 * video, and the file name. A tile with `onClick` is a button; a selected one says so.
 */
export function MediaThumb({ media, size = 'md', selected, onClick, children }: Props) {
  const { t } = useTranslation('media')
  const urls = useViewUrls(media.id, media.has_thumbnail && media.status === 'ready')
  const thumbnail = urls.data?.thumbnail_url ?? null
  const Icon = media.kind === 'video' ? Film : ImageIcon
  const picture = (
    <span
      className={cn(
        'relative flex aspect-square w-full items-center justify-center overflow-hidden rounded-xl border bg-raised',
        selected ? 'border-pink ring-2 ring-pink' : 'border-line',
      )}
    >
      {thumbnail ? (
        <img src={thumbnail} alt="" className="size-full object-cover" loading="lazy" />
      ) : (
        <Icon aria-hidden="true" className="size-8 text-faint" />
      )}
      {media.status !== 'ready' && (
        <Badge variant="outline" className="absolute start-1.5 top-1.5 bg-background">
          {t(`status.${media.status}`)}
        </Badge>
      )}
      {media.kind === 'video' && media.duration_ms != null && (
        <span dir="ltr" className="absolute end-1.5 bottom-1.5 rounded bg-black/70 px-1.5 py-0.5 text-xs text-white">
          {clock(media.duration_ms)}
        </span>
      )}
    </span>
  )
  const name = (
    <span className="block truncate text-start text-xs text-muted-foreground">
      <bdi dir="auto">{media.original_filename ?? t(`kind.${media.kind}`)}</bdi>
    </span>
  )
  return (
    <div className={cn('flex flex-col gap-1.5', SIZE[size])}>
      {onClick ? (
        <button
          type="button"
          onClick={onClick}
          aria-pressed={selected}
          className="flex flex-col gap-1.5 rounded-xl text-start focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-pink"
        >
          {picture}
          {name}
        </button>
      ) : (
        <>
          {picture}
          {name}
        </>
      )}
      {children}
    </div>
  )
}
