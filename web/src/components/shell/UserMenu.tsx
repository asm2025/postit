import {
  EllipsisVertical,
  FileText,
  ListChecks,
  LogOut,
  Palette,
  Plug,
  Radio,
  Sparkles,
  User,
  UserCheck,
  Users,
  type LucideIcon,
} from 'lucide-react'
import { useTranslation } from 'react-i18next'
import { Link, useLocation } from 'react-router'
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuGroup,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from '@/components/ui/dropdown-menu'
import { useConfig } from '@/config/ConfigContext'
import { useAiAvailable } from '@/features/ai/queries'
import { useFailedJobCount } from '@/features/jobs/queries'
import { useMe } from '@/features/me/useMe'
import { useSignOut } from '@/features/me/useSignOut'
import { usePendingCount } from '@/features/users/queries'
import { useFormat } from '@/i18n/useFormat'
import { initials } from '@/lib/format'
import { useAccess } from '@/workspace/useAccess'

/** One page in the menu, marked when it is the current one. */
function MenuLink({
  to,
  Icon,
  onNavigate,
  children,
}: {
  to: string
  Icon: LucideIcon
  onNavigate?: () => void
  children: React.ReactNode
}) {
  const { pathname } = useLocation()
  const current = pathname === to || pathname.startsWith(`${to}/`)
  return (
    <DropdownMenuItem asChild onSelect={onNavigate} className={current ? 'bg-raised font-semibold' : undefined}>
      <Link to={to} aria-current={current ? 'page' : undefined} className="min-h-9 no-underline !text-foreground">
        <Icon className={`size-4 ${current ? 'text-pink' : 'text-muted-foreground'}`} aria-hidden="true" />
        {children}
      </Link>
    </DropdownMenuItem>
  )
}

/** A count after a menu item's name, such as the users waiting for approval. */
function Count({ value, label }: { value: number | undefined; label?: string }) {
  const { number } = useFormat()
  if (!value) return null
  return (
    <span className="ms-auto text-xs text-faint tabular-nums">
      {number(value)}
      {label && <span className="sr-only"> {label}</span>}
    </span>
  )
}

/**
 * The signed-in person's card at the foot of the sidebar. It opens the account menu: the settings
 * pages, the admin pages for an admin, and signing out, last and set apart. The environment shows
 * above it outside production.
 */
export function UserMenu({ onNavigate }: { onNavigate?: () => void }) {
  const { t } = useTranslation()
  const me = useMe()
  const signOut = useSignOut()
  const { runtime } = useConfig()
  const isAdmin = me.data?.role === 'admin'
  const pending = usePendingCount(isAdmin)
  const failed = useFailedJobCount(isAdmin)
  const access = useAccess()
  // Providers are for people who can write posts, and only where the server has AI at all.
  const showAi = useAiAvailable() === true && access.atLeast('edit')
  const name = me.data?.display_name ?? ''
  const email = me.data?.email ?? ''
  // The counts sit inside the closed menu, so the card says there is something to look at.
  const attention = isAdmin && (!!pending.data || !!failed.data)
  return (
    <div className="flex flex-none flex-col gap-3 border-t border-line pt-4">
      {runtime.ENV !== 'production' && (
        <div className="flex items-center gap-2 px-3 text-xs text-muted-foreground">
          <span className="size-[7px] rounded-full bg-warn-icon" aria-hidden="true" />
          {runtime.ENV}
        </div>
      )}
      <DropdownMenu>
        <DropdownMenuTrigger asChild>
          <button
            type="button"
            className="flex w-full cursor-pointer items-center gap-2.5 rounded-xl border border-line bg-surface p-2.5 text-start hover:border-faint data-[state=open]:border-faint"
          >
            <span
              aria-hidden="true"
              className="relative flex size-9 flex-none items-center justify-center rounded-[10px] bg-pink font-display text-sm font-bold text-on-pink"
            >
              {initials(name)}
              {attention && (
                <span className="absolute -end-1 -top-1 size-2.5 rounded-full border-2 border-surface bg-warn-icon" />
              )}
            </span>
            <span className="min-w-0 flex-1">
              <span dir="auto" className="block truncate text-sm font-semibold">
                {name}
              </span>
              <span dir="ltr" className="block truncate text-xs text-muted-foreground rtl:text-end">
                {email}
              </span>
              {attention && <span className="sr-only"> {t('shell.needsAttention')}</span>}
            </span>
            <span className="flex size-11 flex-none items-center justify-center text-muted-foreground">
              <EllipsisVertical className="size-[18px]" aria-hidden="true" />
            </span>
          </button>
        </DropdownMenuTrigger>
        <DropdownMenuContent side="top" className="min-w-56">
          <DropdownMenuLabel dir="ltr" className="truncate font-normal rtl:text-end">
            {email}
          </DropdownMenuLabel>
          <DropdownMenuSeparator />
          <DropdownMenuGroup aria-label={t('shell.settings')}>
            <DropdownMenuLabel className="text-faint">{t('shell.settings')}</DropdownMenuLabel>
            <MenuLink to="/profile" Icon={User} onNavigate={onNavigate}>
              {t('shell.profile')}
            </MenuLink>
            <MenuLink to="/brand" Icon={Palette} onNavigate={onNavigate}>
              {t('shell.brand')}
            </MenuLink>
            {showAi && (
              <MenuLink to="/ai" Icon={Sparkles} onNavigate={onNavigate}>
                {t('shell.ai')}
              </MenuLink>
            )}
            <MenuLink to="/delegations" Icon={UserCheck} onNavigate={onNavigate}>
              {t('shell.delegations')}
            </MenuLink>
          </DropdownMenuGroup>
          {isAdmin && (
            <>
              <DropdownMenuSeparator />
              <DropdownMenuGroup aria-label={t('shell.admin')}>
                <DropdownMenuLabel className="text-faint">{t('shell.admin')}</DropdownMenuLabel>
                <MenuLink to="/users" Icon={Users} onNavigate={onNavigate}>
                  {t('shell.users')}
                  <Count value={pending.data} label={t('shell.pendingUsers')} />
                </MenuLink>
                <MenuLink to="/admin/platforms" Icon={Plug} onNavigate={onNavigate}>
                  {t('shell.platforms')}
                </MenuLink>
                <MenuLink to="/admin/publishing" Icon={Radio} onNavigate={onNavigate}>
                  {t('shell.publishing')}
                </MenuLink>
                <MenuLink to="/audit" Icon={FileText} onNavigate={onNavigate}>
                  {t('shell.audit')}
                </MenuLink>
                <MenuLink to="/jobs" Icon={ListChecks} onNavigate={onNavigate}>
                  {t('shell.jobs')}
                  <Count value={failed.data} label={t('shell.failedJobs')} />
                </MenuLink>
              </DropdownMenuGroup>
            </>
          )}
          <DropdownMenuSeparator />
          <DropdownMenuItem className="min-h-9" onSelect={signOut}>
            <LogOut className="size-4 text-muted-foreground rtl:-scale-x-100" aria-hidden="true" />
            {t('actions.signOut')}
          </DropdownMenuItem>
        </DropdownMenuContent>
      </DropdownMenu>
    </div>
  )
}
