import { MoreHorizontal } from 'lucide-react'
import { useMemo } from 'react'
import { useTranslation } from 'react-i18next'
import { cn } from 'cn'
import { ErrorText } from '@/components/kit/ErrorText'
import { MediaThumb } from '@/components/kit/MediaThumb'
import { PlatformBadge } from '@/components/kit/PlatformBadge'
import { Button } from '@/components/ui/button'
import { DropdownMenu, DropdownMenuContent, DropdownMenuTrigger } from '@/components/ui/dropdown-menu'
import { Popover, PopoverAnchor, PopoverContent } from '@/components/ui/popover'
import { useAllAccounts } from '@/features/accounts/queries'
import { useMediaItems } from '@/features/media/queries'
import { usePlatforms } from '@/features/platforms/queries'
import { PostGlyph } from './PostBlock'
import { PostMenuItems } from './PostMenu'
import { isFinished, postDateTime, safeLink, tintStyle } from './post'
import { useCalendarPost, type DayItem } from './queries'

interface Props {
  entry: DayItem
  anchor: DOMRect
  zone: string
  campaignName: string | null
  onMove?: (() => void) | undefined
  onClose: () => void
}

/** The enlarged post, over its block: its content, and only a menu for actions. */
export function PostDetails({ entry, anchor, zone, campaignName, onMove, onClose }: Props) {
  const { t } = useTranslation(['calendar', 'queue'])
  const { item } = entry
  const post = useCalendarPost(item.post_id)
  const data = post.data
  const media = useMediaItems(data?.media.map((file) => file.media_id) ?? [])
  const accounts = useAllAccounts({ includeDisconnected: true })
  const platforms = usePlatforms()
  const dir = document.documentElement.dir === 'rtl' ? 'rtl' : 'ltr'
  const finished = isFinished(item.status)
  const status = t(`queue:jobStatus.${item.status}`)
  const head = item.text_head === '' ? t('queue:noText') : item.text_head
  const text = data ? (data.text === '' ? t('queue:noText') : data.text) : head
  const when = postDateTime(item.scheduled_at, zone)
  const link = safeLink(data?.link)

  // A snapshot of the block's rectangle: its element may be replaced or gone while the post stays enlarged.
  const virtualRef = useMemo(() => ({ current: { getBoundingClientRect: () => anchor } }), [anchor])

  return (
    <Popover
      open
      onOpenChange={(open) => {
        if (!open) onClose()
      }}
    >
      <PopoverAnchor virtualRef={virtualRef} />
      <PopoverContent
        side="bottom"
        align={dir === 'rtl' ? 'end' : 'start'}
        sideOffset={-anchor.height}
        dir={dir}
        aria-label={t('calendar:details.label')}
        onFocusOutside={(event) => {
          // A press on the text or the link closes the "+N more" list the post was opened from, and FullCalendar then focuses the
          // list's link. That is not the user leaving the post.
          if (event.target instanceof Element && event.target.closest('.postit-calendar-more')) event.preventDefault()
        }}
        className={cn(
          'max-h-(--radix-popover-content-available-height) w-auto max-w-[min(28rem,var(--radix-popover-content-available-width))] min-w-[18.75rem] overflow-y-auto rounded-lg border border-line bg-raised p-3 text-foreground shadow-md ring-0',
          'duration-200 ease-out motion-reduce:animate-none motion-reduce:transition-none',
          finished && 'text-muted-foreground',
        )}
        style={{
          ...tintStyle(item.campaign_color),
          minWidth: `max(${String(anchor.width)}px, 18.75rem)`,
        }}
      >
        <div className="flex flex-col gap-3">
          <div className="flex items-start justify-between gap-2">
            <div className="flex min-w-0 flex-col gap-1">
              <time dateTime={item.scheduled_at} className="font-mono text-xs tabular-nums">
                {when}
              </time>
              <span className="flex items-center gap-1.5 text-sm font-medium">
                <PostGlyph status={item.status} />
                {status}
              </span>
            </div>
            <DropdownMenu dir={dir}>
              <DropdownMenuTrigger asChild>
                <Button
                  type="button"
                  variant="ghost"
                  size="icon"
                  aria-label={t('calendar:item.more')}
                  className="-me-2 -mt-2"
                >
                  <MoreHorizontal aria-hidden="true" />
                </Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent align={dir === 'rtl' ? 'start' : 'end'}>
                <PostMenuItems item={item} onMove={onMove} />
              </DropdownMenuContent>
            </DropdownMenu>
          </div>

          <p className="wrap-anywhere text-sm whitespace-pre-wrap">
            <bdi dir="auto">{text}</bdi>
          </p>
          {post.isPending && <p className="text-sm text-muted-foreground">{t('calendar:details.loading')}</p>}
          {post.isError && <ErrorText error={post.error} />}
          {data && data.overrides.length > 0 && (
            <p className="text-sm text-muted-foreground">{t('calendar:details.ownVersions')}</p>
          )}
          {link && (
            <a href={link} target="_blank" rel="noopener noreferrer" className="text-sm break-all underline">
              {link}
            </a>
          )}
          {media.length > 0 && (
            <div className="flex flex-wrap gap-2">
              {media.map((file) => (
                <MediaThumb key={file.id} media={file} size="sm" />
              ))}
            </div>
          )}

          {item.account_ids.length > 0 && (
            <div className="flex flex-col gap-1">
              <h2 className="text-xs font-medium text-muted-foreground">{t('queue:col.accounts')}</h2>
              <ul className="flex flex-wrap gap-x-3 gap-y-1.5">
                {item.account_ids.map((id) => {
                  const account = accounts.data?.find((one) => one.id === id)
                  const platform = account
                    ? platforms.data?.find((one) => one.platform === account.platform)
                    : undefined
                  return (
                    <li key={id} className="flex items-center gap-1.5 text-sm">
                      {platform && <PlatformBadge platform={platform} size="sm" showName={false} />}
                      <bdi dir="auto">{account?.display_name ?? id}</bdi>
                    </li>
                  )
                })}
              </ul>
            </div>
          )}
          {campaignName !== null && (
            <p className="text-sm">
              <span className="text-muted-foreground">{t('queue:col.campaign')}: </span>
              <bdi dir="auto">{campaignName}</bdi>
            </p>
          )}
        </div>
      </PopoverContent>
    </Popover>
  )
}
