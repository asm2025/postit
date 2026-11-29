import {
  ChevronDown,
  FileText,
  Home,
  History,
  ListChecks,
  ListTodo,
  SquarePen,
  Megaphone,
  Palette,
  LogOut,
  ImageIcon,
  Menu,
  Pin,
  PinOff,
  Plug,
  Radio,
  Share2,
  Sparkles,
  User,
  UserCheck,
  Users,
  type LucideIcon,
} from 'lucide-react'
import { useEffect, useId, useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { useDefaultLayout } from 'react-resizable-panels'
import { NavLink, Outlet, useLocation, useNavigate, useSearchParams } from 'react-router'
import { Eyebrow } from '@/components/kit/Eyebrow'
import { Logo } from '@/components/Logo'
import {
  CONTENT_PANEL_ID,
  SIDEBAR_LAYOUT_ID,
  SIDEBAR_MAX,
  SIDEBAR_MIN,
  SIDEBAR_PANEL_ID,
  clampPercent,
  safeStorage,
  useIsDesktop,
  useSectionCollapsed,
  useSidebarPinned,
} from '@/components/shell/sidebarLayout'
import { ResizableHandle, ResizablePanel, ResizablePanelGroup } from '@/components/ui/resizable'
import { Sheet, SheetContent, SheetTitle, SheetTrigger } from '@/components/ui/sheet'
import { useConfig } from '@/config/ConfigContext'
import { useAiAvailable } from '@/features/ai/queries'
import { useMe } from '@/features/me/useMe'
import { NotificationBell } from '@/features/notifications/NotificationBell'
import { useNotification } from '@/features/notifications/queries'
import { useOpenNotification } from '@/features/notifications/useOpenNotification'
import { useWorkspace } from '@/workspace/context'
import { useAccess } from '@/workspace/useAccess'
import { WorkspaceBanner } from '@/workspace/WorkspaceBanner'
import { WorkspaceSwitcher } from '@/workspace/WorkspaceSwitcher'
import { useSignOut } from '@/features/me/useSignOut'
import { useFailedJobCount } from '@/features/jobs/queries'
import { usePendingCount } from '@/features/users/queries'
import { useFormat } from '@/i18n/useFormat'
import { initials } from '@/lib/format'
import { ThemeToggle } from '@/theme/ThemeToggle'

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

/**
 * A titled group of links that folds away under its title, remembered across reloads. Folded, its
 * title shows when the current page is inside, and a dot when something inside needs attention.
 */
function NavSection({
  id,
  title,
  paths,
  attention = false,
  children,
}: {
  id: string
  title: string
  /** The pages the section links to, to tell when the current page is inside it. */
  paths: readonly string[]
  attention?: boolean
  children: React.ReactNode
}) {
  const { t } = useTranslation()
  const [collapsed, toggle] = useSectionCollapsed(id)
  const { pathname } = useLocation()
  const listId = useId()
  const current = collapsed && paths.some((p) => pathname === p || pathname.startsWith(`${p}/`))
  return (
    <div className="flex flex-col gap-0.5">
      <button
        type="button"
        aria-expanded={!collapsed}
        aria-controls={listId}
        onClick={toggle}
        className={`flex min-h-8 cursor-pointer items-center gap-2 rounded-[10px] border-0 bg-transparent px-3 hover:bg-raised ${
          current ? 'text-foreground' : 'text-faint'
        }`}
      >
        <Eyebrow as="span" className="text-[11px] text-current rtl:text-[15px]">
          {title}
        </Eyebrow>
        {collapsed && attention && (
          <span className="size-1.5 rounded-full bg-pink">
            <span className="sr-only"> {t('shell.needsAttention')}</span>
          </span>
        )}
        <ChevronDown
          aria-hidden="true"
          className={`ms-auto size-4 transition-transform ${collapsed ? '-rotate-90 rtl:rotate-90' : ''}`}
        />
      </button>
      <div id={listId} hidden={collapsed} className="flex flex-col gap-0.5">
        {children}
      </div>
    </div>
  )
}

const SETTINGS_PATHS = ['/profile', '/brand', '/ai', '/delegations']
const ADMIN_PATHS = ['/users', '/admin/platforms', '/admin/publishing', '/audit', '/jobs']

function Nav({ onNavigate }: { onNavigate?: () => void }) {
  const { t } = useTranslation()
  const { number } = useFormat()
  const me = useMe()
  const isAdmin = me.data?.role === 'admin'
  const pending = usePendingCount(isAdmin)
  const failed = useFailedJobCount(isAdmin)
  const access = useAccess()
  // Providers are for people who can write posts, and only where the server has AI at all.
  const showAi = useAiAvailable() === true && access.atLeast('edit')
  return (
    <nav
      aria-label={t('shell.mainNav')}
      className="flex flex-col gap-[22px]"
      // Following a link closes the overlay; folding a section does not.
      onClick={(event) => {
        if (event.target instanceof Element && event.target.closest('a')) onNavigate?.()
      }}
    >
      <div className="flex flex-col gap-0.5">
        <NavItem to="/" end Icon={Home}>
          {t('shell.home')}
        </NavItem>
        <NavItem to="/compose" Icon={SquarePen}>
          {t('shell.compose')}
        </NavItem>
        <NavItem to="/queue" Icon={ListTodo}>
          {t('shell.queue')}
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
        <NavItem to="/accounts" Icon={Share2}>
          {t('shell.accounts')}
        </NavItem>
      </div>
      <NavSection id="settings" title={t('shell.settings')} paths={SETTINGS_PATHS}>
        <NavItem to="/profile" Icon={User}>
          {t('shell.profile')}
        </NavItem>
        <NavItem to="/brand" Icon={Palette}>
          {t('shell.brand')}
        </NavItem>
        {showAi && (
          <NavItem to="/ai" Icon={Sparkles}>
            {t('shell.ai')}
          </NavItem>
        )}
        <NavItem to="/delegations" Icon={UserCheck}>
          {t('shell.delegations')}
        </NavItem>
      </NavSection>
      {isAdmin && (
        <NavSection id="admin" title={t('shell.admin')} paths={ADMIN_PATHS} attention={!!pending.data || !!failed.data}>
          <NavItem to="/users" Icon={Users}>
            <span className="flex-1">{t('shell.users')}</span>
            {!!pending.data && <span className="text-xs text-faint tabular-nums">{number(pending.data)}</span>}
          </NavItem>
          <NavItem to="/admin/platforms" Icon={Plug}>
            {t('shell.platforms')}
          </NavItem>
          <NavItem to="/admin/publishing" Icon={Radio}>
            {t('shell.publishing')}
          </NavItem>
          <NavItem to="/audit" Icon={FileText}>
            {t('shell.audit')}
          </NavItem>
          <NavItem to="/jobs" Icon={ListChecks}>
            <span className="flex-1">{t('shell.jobs')}</span>
            {!!failed.data && (
              <span className="text-xs text-faint tabular-nums">
                {number(failed.data)}
                <span className="sr-only"> {t('shell.failedJobs')}</span>
              </span>
            )}
          </NavItem>
        </NavSection>
      )}
    </nav>
  )
}

function SidebarFooter() {
  const { t } = useTranslation()
  const me = useMe()
  const signOut = useSignOut()
  const { runtime } = useConfig()
  const name = me.data?.display_name ?? ''
  return (
    <div className="flex flex-none flex-col gap-3 border-t border-line pt-4">
      <div className="flex items-center gap-2 px-3 text-xs text-muted-foreground">
        <span className="size-[7px] rounded-full bg-warn-icon" aria-hidden="true" />
        {runtime.ENV}
      </div>
      <div className="flex items-center gap-2.5 rounded-xl border border-line bg-surface p-2.5">
        <div
          aria-hidden="true"
          className="flex size-9 flex-none items-center justify-center rounded-[10px] bg-pink font-display text-sm font-bold text-on-pink"
        >
          {initials(name)}
        </div>
        <div className="min-w-0 flex-1">
          <div dir="auto" className="truncate text-sm font-semibold">
            {name}
          </div>
          <div dir="ltr" className="truncate text-xs text-muted-foreground rtl:text-end">
            {me.data?.email ?? ''}
          </div>
        </div>
        <button
          type="button"
          aria-label={t('actions.signOut')}
          onClick={signOut}
          className="flex size-11 flex-none cursor-pointer items-center justify-center rounded-[10px] border border-transparent bg-transparent text-muted-foreground hover:border-faint"
        >
          <LogOut className="size-[18px] rtl:-scale-x-100" aria-hidden="true" />
        </button>
      </div>
    </div>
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
  const PinIcon = pin?.pinned ? PinOff : Pin
  return (
    // Fills its column: the logo row stays at the top and the user card at the bottom, and only the
    // part between them scrolls.
    <div className="flex min-h-0 flex-1 flex-col gap-4">
      <div className="flex flex-none items-center gap-2 px-3 py-1 text-ink">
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
      {/* Reaches the sidebar's edges, so its scrollbar sits on the border and focus rings are not
          cut off. */}
      <div data-testid="sidebar-scroll" className="-mx-4 flex min-h-0 flex-1 flex-col gap-7 overflow-y-auto px-4 py-3">
        <WorkspaceSwitcher />
        <Nav onNavigate={onNavigate} />
      </div>
      <SidebarFooter />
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

export function Shell() {
  const { t } = useTranslation()
  const { workspaceKey } = useWorkspace()
  const isDesktop = useIsDesktop()
  const [pinned, setPinned] = useSidebarPinned()
  const docked = isDesktop && pinned
  const { defaultLayout, onLayoutChanged } = useDefaultLayout({ id: SIDEBAR_LAYOUT_ID, storage: safeStorage })
  const saved = clampPercent(defaultLayout?.[SIDEBAR_PANEL_ID])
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
  useEffect(() => cancelHide, [])
  const menuButton = useRef<HTMLButtonElement>(null)
  const unpinButton = useRef<HTMLButtonElement>(null)
  /** The button to focus once docking changes: the focused pin button is gone by then. */
  const focusAfterDock = useRef<React.RefObject<HTMLButtonElement | null>>(null)
  useEffect(() => {
    focusAfterDock.current?.current?.focus()
    focusAfterDock.current = null
  }, [docked])
  useOpenFromPush()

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
          orientation="horizontal"
          defaultLayout={docked ? defaultLayout : undefined}
          onLayoutChanged={(layout, meta) => {
            // Removing the sidebar panel must not save `{"content":100}` over the saved width.
            if (SIDEBAR_PANEL_ID in layout) onLayoutChanged(layout, meta)
          }}
        >
          {docked && [
            <ResizablePanel
              key={SIDEBAR_PANEL_ID}
              id={SIDEBAR_PANEL_ID}
              defaultSize={`${String(saved)}%`}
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
                {/* Keyed on the workspace, so every page, form, and dialog of the old one unmounts. */}
                <Outlet key={workspaceKey} />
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
        style={{ '--sidebar-overlay': `${String(saved)}vw` } as React.CSSProperties}
        className="p-4 py-6 md:w-(--sidebar-overlay)! md:max-w-none!"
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
      </SheetContent>
    </Sheet>
  )
}
