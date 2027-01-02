import {
  Bell,
  BookUser,
  CalendarDays,
  Home,
  History,
  ImageIcon,
  ListTodo,
  Megaphone,
  Menu,
  Pin,
  PinOff,
  Share2,
  SquarePen,
  type LucideIcon,
} from 'lucide-react'
import { useEffect, useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { useDefaultLayout, useGroupRef } from 'react-resizable-panels'
import { NavLink, Outlet, useNavigate, useSearchParams } from 'react-router'
import { LegalLinks } from '@/components/LegalLinks'
import { Logo } from '@/components/Logo'
import {
  CONTENT_PANEL_ID,
  SIDEBAR_KEY_STEP,
  SIDEBAR_LAYOUT_ID,
  SIDEBAR_MAX,
  SIDEBAR_MIN,
  SIDEBAR_PANEL_ID,
  clampPercent,
  readSidebarWidth,
  safeStorage,
  useIsDesktop,
  useSidebarPinned,
  writeSidebarWidth,
} from '@/components/shell/sidebarLayout'
import { TrailBar } from '@/components/shell/TrailBar'
import { UserMenu } from '@/components/shell/UserMenu'
import { ResizableHandle, ResizablePanel, ResizablePanelGroup } from '@/components/ui/resizable'
import { Sheet, SheetContent, SheetTitle, SheetTrigger } from '@/components/ui/sheet'
import { useConfig } from '@/config/ConfigContext'
import { useAdoptTimeZone } from '@/features/me/useAdoptTimeZone'
import { NotificationBell } from '@/features/notifications/NotificationBell'
import { useNotification } from '@/features/notifications/queries'
import { useOpenNotification } from '@/features/notifications/useOpenNotification'
import { useSetupRedirect } from '@/features/setup/useSetupRedirect'
import { ThemeToggle } from '@/theme/ThemeToggle'
import { useWorkspace } from '@/workspace/context'
import { WorkspaceBanner } from '@/workspace/WorkspaceBanner'
import { WorkspaceSwitcher } from '@/workspace/WorkspaceSwitcher'

function NavItem({
  to,
  end,
  Icon,
  children,
}: {
  to: string
  end?: boolean
  Icon: LucideIcon
  children: React.ReactNode
}) {
  return (
    <NavLink
      to={to}
      end={end}
      className={({ isActive }) =>
        `flex min-h-11 items-center gap-3 rounded-[10px] px-3 no-underline ${
          isActive ? 'bg-raised font-semibold !text-foreground' : 'font-medium !text-muted-foreground hover:bg-raised'
        }`
      }
    >
      {({ isActive }) => (
        <>
          <Icon className={`size-[18px] ${isActive ? 'text-pink' : ''}`} aria-hidden="true" />
          {children}
        </>
      )}
    </NavLink>
  )
}

/** The publishing pages. Settings and admin pages are in the account menu on the user card. */
function Nav({ onNavigate }: { onNavigate?: () => void }) {
  const { t } = useTranslation()
  return (
    <nav aria-label={t('shell.mainNav')} className="flex flex-col gap-0.5" onClick={onNavigate}>
      <NavItem to="/" end Icon={Home}>
        {t('shell.home')}
      </NavItem>
      <NavItem to="/compose" Icon={SquarePen}>
        {t('shell.compose')}
      </NavItem>
      <NavItem to="/queue" Icon={ListTodo}>
        {t('shell.queue')}
      </NavItem>
      <NavItem to="/calendar" Icon={CalendarDays}>
        {t('shell.calendar')}
      </NavItem>
      <NavItem to="/history" Icon={History}>
        {t('shell.history')}
      </NavItem>
      <NavItem to="/media" Icon={ImageIcon}>
        {t('shell.media')}
      </NavItem>
      <NavItem to="/campaigns" Icon={Megaphone}>
        {t('shell.campaigns')}
      </NavItem>
      <NavItem to="/contacts" Icon={BookUser}>
        {t('shell.contacts')}
      </NavItem>
      <NavItem to="/accounts" Icon={Share2}>
        {t('shell.accounts')}
      </NavItem>
      <NavItem to="/notifications" Icon={Bell}>
        {t('shell.notifications')}
      </NavItem>
    </nav>
  )
}

interface PinToggle {
  pinned: boolean
  onToggle: () => void
}

function Sidebar({
  onNavigate,
  pin,
  pinRef,
}: {
  onNavigate?: () => void
  pin?: PinToggle
  /** Set on the docked sidebar, so focus can land on its pin button after pinning from the overlay. */
  pinRef?: React.Ref<HTMLButtonElement>
}) {
  const { t } = useTranslation()
  const { runtime } = useConfig()
  const PinIcon = pin?.pinned ? PinOff : Pin
  return (
    // Fills its column: the logo row stays at the top and the user card at the bottom, and only the
    // part between them scrolls.
    <div className="flex min-h-0 flex-1 flex-col gap-4">
      <div className="flex flex-none flex-col gap-1.5">
        <div className="flex items-center gap-2 px-3 py-1 text-ink">
          <Logo className="h-[37px] w-[92px]" />
          {pin && (
            <button
              ref={pinRef}
              type="button"
              aria-label={t(pin.pinned ? 'shell.unpin' : 'shell.pin')}
              onClick={pin.onToggle}
              className="ms-auto flex size-11 flex-none cursor-pointer items-center justify-center rounded-[10px] border border-transparent bg-transparent text-muted-foreground hover:border-faint"
            >
              <PinIcon className="size-[18px]" aria-hidden="true" />
            </button>
          )}
        </div>
        {runtime.ENV !== 'production' && (
          <div data-testid="sidebar-env" className="flex items-center gap-2 px-3 text-xs text-muted-foreground">
            <span className="size-[7px] rounded-full bg-warn-icon" aria-hidden="true" />
            {runtime.ENV}
          </div>
        )}
      </div>
      {/* Reaches the sidebar's edges, so its scrollbar sits on the border and focus rings are not
          cut off. */}
      <div data-testid="sidebar-scroll" className="-mx-4 flex min-h-0 flex-1 flex-col gap-7 overflow-y-auto px-4 py-3">
        <WorkspaceSwitcher />
        <Nav onNavigate={onNavigate} />
      </div>
      <UserMenu onNavigate={onNavigate} />
    </div>
  )
}

/**
 * A Web Push click opens `/?notification=<id>`: load that notification and open it as a click on
 * the bell would, which leaves the address. An ID that is gone lands on the list instead.
 */
function useOpenFromPush() {
  const [params] = useSearchParams()
  const navigate = useNavigate()
  const open = useOpenNotification()
  const id = params.get('notification')
  const notification = useNotification(id)
  const handled = useRef<string | null>(null)
  useEffect(() => {
    if (id === null || handled.current === id) return
    if (notification.data) {
      handled.current = id
      open(notification.data)
    } else if (notification.isError) {
      handled.current = id
      void navigate('/notifications', { replace: true })
    }
  }, [id, notification.data, notification.isError, open, navigate])
}

/** Grace time before an edge-opened overlay hides, so overshooting its edge does not close it. */
const AUTO_HIDE_MS = 300

function isRtl(): boolean {
  return document.documentElement.dir === 'rtl' || getComputedStyle(document.documentElement).direction === 'rtl'
}

export function Shell() {
  const { t } = useTranslation()
  const { workspaceKey } = useWorkspace()
  const isDesktop = useIsDesktop()
  const [pinned, setPinned] = useSidebarPinned()
  const docked = isDesktop && pinned
  const { defaultLayout, onLayoutChanged } = useDefaultLayout({ id: SIDEBAR_LAYOUT_ID, storage: safeStorage })
  const [sidebarWidth, setSidebarWidth] = useState(readSidebarWidth)
  const sidebarWidthRef = useRef(sidebarWidth)
  const [resizingOverlay, setResizingOverlay] = useState(false)
  const draggingRef = useRef(false)
  const stopDragRef = useRef<(() => void) | null>(null)
  const groupRef = useGroupRef()
  const [open, setOpen] = useState(false)
  // A sheet left open when the sidebar docks (pinned, or the window widened) stays closed after.
  if (open && docked) setOpen(false)
  /** The overlay was opened by hovering the screen edge, so it must not move focus. */
  const hoverOpened = useRef(false)
  /**
   * The edge opens the overlay only once the pointer has been over the page since it closed: a
   * browser fires `pointerenter` again when the sheet leaves from under a cursor resting there.
   */
  const edgeArmed = useRef(true)
  const closeSheet = () => {
    edgeArmed.current = false
    setOpen(false)
  }
  /**
   * An edge-opened overlay hides when the pointer leaves it, as an auto-hide panel does, until the
   * user clicks or focuses inside it; a menu-opened one stays until dismissed.
   */
  const autoHide = useRef(false)
  const hideTimer = useRef<number | undefined>(undefined)
  const cancelHide = () => {
    window.clearTimeout(hideTimer.current)
    hideTimer.current = undefined
  }
  useEffect(() => {
    return () => {
      cancelHide()
      stopDragRef.current?.()
    }
  }, [])
  /**
   * Set while undocked, until the group reports its first layout after docking. That one is the
   * layout the library cached when the sidebar was last docked, not a choice the user made.
   */
  const redocking = useRef(false)
  useEffect(() => {
    if (!docked) redocking.current = true
  }, [docked])
  const startOverlayResize = (event: React.PointerEvent<HTMLDivElement>) => {
    if (event.button !== 0) return
    event.preventDefault()
    autoHide.current = false
    cancelHide()
    stopDragRef.current?.()
    draggingRef.current = true
    setResizingOverlay(true)
    try {
      event.currentTarget.setPointerCapture(event.pointerId)
    } catch {
      // jsdom and synthetic pointer events may not support pointer capture.
    }
    const prevUserSelect = document.body.style.userSelect
    const prevCursor = document.body.style.cursor
    document.body.style.userSelect = 'none'
    document.body.style.cursor = 'ew-resize'

    const onMove = (e: PointerEvent) => {
      if (window.innerWidth <= 0) return
      const raw = isRtl()
        ? ((window.innerWidth - e.clientX) / window.innerWidth) * 100
        : (e.clientX / window.innerWidth) * 100
      const next = clampPercent(raw)
      sidebarWidthRef.current = next
      setSidebarWidth(next)
    }

    const cleanup = (persist: boolean) => {
      window.removeEventListener('pointermove', onMove)
      window.removeEventListener('pointerup', onEnd)
      window.removeEventListener('pointercancel', onEnd)
      document.body.style.userSelect = prevUserSelect
      document.body.style.cursor = prevCursor
      draggingRef.current = false
      stopDragRef.current = null
      if (persist) {
        setResizingOverlay(false)
        const committed = writeSidebarWidth(sidebarWidthRef.current)
        sidebarWidthRef.current = committed
        setSidebarWidth(committed)
      }
    }

    const onEnd = () => {
      cleanup(true)
    }

    stopDragRef.current = () => {
      cleanup(false)
    }
    window.addEventListener('pointermove', onMove)
    window.addEventListener('pointerup', onEnd)
    window.addEventListener('pointercancel', onEnd)
  }

  const onOverlayResizeKeyDown = (event: React.KeyboardEvent<HTMLDivElement>) => {
    const rtl = isRtl()
    let target: number
    switch (event.key) {
      case 'ArrowRight':
        target = sidebarWidthRef.current + (rtl ? -SIDEBAR_KEY_STEP : SIDEBAR_KEY_STEP)
        break
      case 'ArrowLeft':
        target = sidebarWidthRef.current + (rtl ? SIDEBAR_KEY_STEP : -SIDEBAR_KEY_STEP)
        break
      case 'Home':
        target = SIDEBAR_MIN
        break
      case 'End':
        target = SIDEBAR_MAX
        break
      default:
        return
    }
    event.preventDefault()
    const committed = writeSidebarWidth(target)
    sidebarWidthRef.current = committed
    setSidebarWidth(committed)
  }
  const menuButton = useRef<HTMLButtonElement>(null)
  const unpinButton = useRef<HTMLButtonElement>(null)
  /** The button to focus once docking changes: the focused pin button is gone by then. */
  const focusAfterDock = useRef<React.RefObject<HTMLButtonElement | null>>(null)
  useEffect(() => {
    focusAfterDock.current?.current?.focus()
    focusAfterDock.current = null
  }, [docked])
  useOpenFromPush()
  useSetupRedirect()
  useAdoptTimeZone()

  const pin: PinToggle | undefined = isDesktop
    ? {
        pinned,
        onToggle: () => {
          focusAfterDock.current = pinned ? menuButton : unpinButton
          setPinned(!pinned)
        },
      }
    : undefined

  return (
    <Sheet
      open={open && !docked}
      onOpenChange={(next) => {
        if (next) {
          hoverOpened.current = false
          autoHide.current = false
          cancelHide()
          setOpen(true)
        } else {
          closeSheet()
        }
      }}
      modal={!isDesktop}
    >
      <div
        className="flex h-dvh"
        onPointerMove={() => {
          edgeArmed.current = true
        }}
      >
        <ResizablePanelGroup
          groupRef={groupRef}
          orientation="horizontal"
          defaultLayout={docked ? defaultLayout : undefined}
          onLayoutChanged={(layout, meta) => {
            // Removing the sidebar panel must not save `{"content":100}` over the saved width.
            if (!(SIDEBAR_PANEL_ID in layout)) return
            const next = clampPercent(layout[SIDEBAR_PANEL_ID])
            if (redocking.current && !meta.isUserInteraction) {
              redocking.current = false
              const target = sidebarWidthRef.current
              if (Math.abs(next - target) > 0.01) {
                // The group is still mounting and ignores changes until its effects have run.
                queueMicrotask(() => {
                  groupRef.current?.setLayout({ [SIDEBAR_PANEL_ID]: target, [CONTENT_PANEL_ID]: 100 - target })
                })
                return
              }
            }
            onLayoutChanged(layout, meta)
            sidebarWidthRef.current = next
            setSidebarWidth(next)
          }}
        >
          {docked && [
            <ResizablePanel
              key={SIDEBAR_PANEL_ID}
              id={SIDEBAR_PANEL_ID}
              defaultSize={`${String(sidebarWidth)}%`}
              minSize={`${String(SIDEBAR_MIN)}%`}
              maxSize={`${String(SIDEBAR_MAX)}%`}
            >
              <aside className="flex h-full flex-col border-e border-line p-4 py-6">
                <Sidebar pin={pin} pinRef={unpinButton} />
              </aside>
            </ResizablePanel>,
            <ResizableHandle key="handle" aria-label={t('shell.resize')} />,
          ]}
          {/* The page's scroll container; keyed, so docking never remounts the page. */}
          <ResizablePanel key={CONTENT_PANEL_ID} id={CONTENT_PANEL_ID} className="flex min-w-0 flex-col">
            <header className="flex items-center gap-2 px-5 pt-4 md:px-14">
              {!docked && (
                <SheetTrigger asChild>
                  <button
                    ref={menuButton}
                    type="button"
                    aria-label={t('shell.openMenu')}
                    className="flex size-11 cursor-pointer items-center justify-center rounded-[10px] border border-line bg-surface"
                  >
                    <Menu className="size-5" aria-hidden="true" />
                  </button>
                </SheetTrigger>
              )}
              <div className="ms-auto flex items-center gap-2">
                <NotificationBell />
                <ThemeToggle />
              </div>
            </header>
            <WorkspaceBanner />
            <main className="flex min-w-0 flex-1 flex-col px-5 pt-6 pb-14 md:px-14">
              {/* Fills the height, so a page can pin a section (the danger zone) to the bottom. */}
              <div className="mx-auto flex w-full max-w-[1120px] flex-1 flex-col">
                <TrailBar />
                {/* Keyed on the workspace, so every page, form, and dialog of the old one unmounts. */}
                <Outlet key={workspaceKey} />
                <LegalLinks className="mt-auto pt-8 [&>nav]:border-t [&>nav]:border-line-soft [&>nav]:pt-6" />
              </div>
            </main>
          </ResizablePanel>
        </ResizablePanelGroup>
      </div>
      {isDesktop && !pinned && (
        <div
          data-testid="sidebar-edge"
          aria-hidden="true"
          className="fixed inset-y-0 start-0 z-40 w-2"
          onPointerEnter={() => {
            if (open || !edgeArmed.current) return
            hoverOpened.current = true
            autoHide.current = true
            cancelHide()
            setOpen(true)
          }}
        />
      )}
      <SheetContent
        side="inline-start"
        showCloseButton={!isDesktop}
        style={{ '--sidebar-overlay': `${String(sidebarWidth)}vw` } as React.CSSProperties}
        className={`p-4 py-6 md:w-(--sidebar-overlay)! md:max-w-none! ${resizingOverlay ? 'transition-none!' : ''}`}
        onInteractOutside={(event) => {
          if (draggingRef.current) event.preventDefault()
        }}
        onOpenAutoFocus={(event) => {
          if (hoverOpened.current) event.preventDefault()
        }}
        // React treats portaled children (the workspace switcher's list) as inside, so moving into
        // them is not a leave.
        onPointerEnter={cancelHide}
        onPointerLeave={() => {
          if (!autoHide.current) return
          cancelHide()
          hideTimer.current = window.setTimeout(() => {
            setOpen(false)
          }, AUTO_HIDE_MS)
        }}
        // A click or keyboard use inside focuses the sheet: from then on it stays until dismissed.
        onFocus={() => {
          autoHide.current = false
          cancelHide()
        }}
        onCloseAutoFocus={(event) => {
          // Leave focus on the page after a hover open; with the menu button gone (docked), there is
          // nothing to return to and the pin toggle places focus itself.
          if (hoverOpened.current || menuButton.current === null) event.preventDefault()
        }}
      >
        <SheetTitle className="sr-only">postit</SheetTitle>
        <Sidebar pin={pin} onNavigate={closeSheet} />
        {isDesktop && (
          <div
            role="separator"
            aria-orientation="vertical"
            aria-label={t('shell.resize')}
            aria-valuemin={SIDEBAR_MIN}
            aria-valuemax={SIDEBAR_MAX}
            aria-valuenow={Math.round(sidebarWidth)}
            tabIndex={0}
            data-testid="sidebar-overlay-handle"
            className="absolute inset-y-0 -end-1.5 z-10 w-3 cursor-ew-resize touch-none after:absolute after:inset-y-0 after:start-1/2 after:w-px after:-translate-x-1/2 hover:after:bg-pink/60 focus-visible:outline-none focus-visible:after:w-0.5 focus-visible:after:bg-ring rtl:after:translate-x-1/2"
            onPointerDown={startOverlayResize}
            onKeyDown={onOverlayResizeKeyDown}
          />
        )}
      </SheetContent>
    </Sheet>
  )
}
