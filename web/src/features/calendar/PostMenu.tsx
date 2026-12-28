import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuTrigger } from '@/components/ui/dropdown-menu'
import type { CalendarItem } from './queries'

interface ItemsProps {
  item: CalendarItem
  onMove?: (() => void) | undefined
}

/** The entries of a post's menu: its job page, and moving it when the caller can move it. */
export function PostMenuItems({ item, onMove }: ItemsProps) {
  const { t } = useTranslation('calendar')
  return (
    <>
      <DropdownMenuItem asChild>
        <Link to={`/publish-jobs/${item.job_id}`}>{t('menu.open')}</Link>
      </DropdownMenuItem>
      {onMove && <DropdownMenuItem onSelect={onMove}>{t('menu.move')}</DropdownMenuItem>}
    </>
  )
}

interface MenuProps {
  item: CalendarItem | null
  at: { x: number; y: number }
  onMove?: (() => void) | undefined
  onClose: () => void
}

/** The post menu opened at a point of the window, from a right-click or the keyboard's menu key. */
export function PostMenu({ item, at, onMove, onClose }: MenuProps) {
  const { t } = useTranslation('calendar')
  const dir = document.documentElement.dir === 'rtl' ? 'rtl' : 'ltr'
  return (
    <DropdownMenu
      open={item !== null}
      onOpenChange={(open) => {
        if (!open) onClose()
      }}
      dir={dir}
    >
      <DropdownMenuTrigger asChild>
        <button
          type="button"
          aria-label={t('menu.label')}
          tabIndex={-1}
          style={{
            position: 'fixed',
            left: at.x,
            top: at.y,
            width: 1,
            height: 1,
            padding: 0,
            border: 0,
            background: 'transparent',
            opacity: 0,
            pointerEvents: 'none',
          }}
        />
      </DropdownMenuTrigger>
      {item && (
        <DropdownMenuContent
          align={dir === 'rtl' ? 'end' : 'start'}
          sideOffset={0}
          onCloseAutoFocus={(event) => {
            event.preventDefault()
          }}
        >
          <PostMenuItems item={item} onMove={onMove} />
        </DropdownMenuContent>
      )}
    </DropdownMenu>
  )
}

let lastPointerType: string | null = null

/**
 * Remembers the latest pointer or key event's kind, so a touch context menu is rejected even on browsers whose
 * `contextmenu` event has no `pointerType`.
 */
export function notePointerType(pointerType: string | null): void {
  lastPointerType = pointerType
}

/**
 * Where the menu opens for a context-menu event: nowhere for touch, the pointer when it is over the block, and the
 * block's lower inline-start corner for the keyboard, which has no pointer.
 */
export function menuPoint(event: MouseEvent, block: HTMLElement): { x: number; y: number } | null {
  const pointerType = (event as MouseEvent & { pointerType?: string }).pointerType
  if (pointerType === 'touch' || lastPointerType === 'touch') return null
  const rect = block.getBoundingClientRect()
  const overBlock =
    event.clientX >= rect.left &&
    event.clientX <= rect.right &&
    event.clientY >= rect.top &&
    event.clientY <= rect.bottom
  if (overBlock) return { x: event.clientX, y: event.clientY }
  const rtl = document.documentElement.dir === 'rtl' || getComputedStyle(document.documentElement).direction === 'rtl'
  return { x: rtl ? rect.right : rect.left, y: rect.bottom }
}
