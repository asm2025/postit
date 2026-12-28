import { lazy, Suspense } from 'react'
import { createBrowserRouter, type RouteObject } from 'react-router'
import { SECTIONS, type TrailHandle } from '@/components/shell/crumbs'
import { Shell } from '@/components/Shell'
import { NotFoundPage } from '@/components/shell/NotFoundPage'
import { CallbackPage } from '@/features/me/CallbackPage'
import { Gate, RequireAdmin, RequireSession } from '@/features/me/Gate'
import { LoginPage } from '@/features/me/LoginPage'
import { Loading, PageLoadError } from '@/features/me/StatusScreens'
import { ProfilePage } from '@/features/me/ProfilePage'
import { PlatformsPage } from '@/features/admin/PlatformsPage'
import { PublishingPage } from '@/features/admin/PublishingPage'
import { AuditPage } from '@/features/audit/AuditPage'
import { DelegationsPage } from '@/features/delegations/DelegationsPage'
import { AccountDetailPage } from '@/features/accounts/AccountDetailPage'
import { AccountTrail, ConnectPlatformTrail } from '@/features/accounts/trails'
import { OAuthDonePage } from '@/features/accounts/connect/OAuthDonePage'
import { ConnectPage } from '@/features/accounts/connect/ConnectPage'
import { ImportPage } from '@/features/accounts/import/ImportPage'
import { AccountsPage } from '@/features/accounts/AccountsPage'
import { AddProviderPage } from '@/features/ai/AddProviderPage'
import { HistoryPage as AiHistoryPage } from '@/features/ai/HistoryPage'
import { ProvidersPage } from '@/features/ai/ProvidersPage'
import { ProviderPage } from '@/features/ai/ProviderPage'
import { ProviderTrail } from '@/features/ai/ProviderTrail'
import { RequireAi } from '@/features/ai/RequireAi'
import { TargetGroupsPage } from '@/features/accounts/TargetGroupsPage'
import { HomePage } from '@/features/home/HomePage'
import { SetupWizard } from '@/features/setup/SetupWizard'
import { NotificationsPage } from '@/features/notifications/NotificationsPage'
import { ComposerRoute } from '@/features/compose/ComposerPage'
import { PostTrail } from '@/features/compose/PostTrail'
import { DraftsPage } from '@/features/compose/DraftsPage'
import { PublishJobPage } from '@/features/queue/PublishJobPage'
import { PublishJobTrail } from '@/features/queue/JobTrail'
import { HistoryPage } from '@/features/queue/HistoryPage'
import { QueuePage } from '@/features/queue/QueuePage'
import { BrandProfilePage } from '@/features/brand/BrandProfilePage'
import { CampaignsPage } from '@/features/campaigns/CampaignsPage'
import { ContactPage } from '@/features/contacts/ContactPage'
import { ContactsPage } from '@/features/contacts/ContactsPage'
import { ContactTrail } from '@/features/contacts/ContactTrail'
import { ImportContactsPage } from '@/features/contacts/import/ImportContactsPage'
import { ListsPage } from '@/features/contacts/ListsPage'
import { SuppressionsPage } from '@/features/contacts/SuppressionsPage'
import { MediaPage } from '@/features/media/MediaPage'
import { JobDetailPage } from '@/features/jobs/JobDetailPage'
import { JobTrail } from '@/features/jobs/JobTrail'
import { JobsDashboard } from '@/features/jobs/JobsDashboard'
import { JobsList } from '@/features/jobs/JobsList'
import { RecurringPage } from '@/features/jobs/RecurringPage'
import { UsersPage } from '@/features/users/UsersPage'
import { RequireOwn } from '@/workspace/RequireOwn'
import { WorkspaceProvider } from '@/workspace/WorkspaceProvider'

/**
 * Pages reached from the shell's own navigation: the sidebar, the account menu, and the jobs tabs. They show
 * no breadcrumb trail; every other page inside the shell must carry one in `handle`.
 */
export const TOP_LEVEL_PATHS: readonly string[] = [
  '/',
  '/compose',
  '/queue',
  '/calendar',
  '/history',
  '/media',
  '/campaigns',
  '/contacts',
  '/contacts/lists',
  '/contacts/suppressions',
  '/accounts',
  '/notifications',
  '/profile',
  '/brand',
  '/ai',
  '/delegations',
  '/users',
  '/admin/platforms',
  '/admin/publishing',
  '/audit',
  '/jobs',
  '/jobs/list',
  '/jobs/recurring',
]

// The calendar page is loaded on demand, so FullCalendar does not slow the first page.
// eslint-disable-next-line react-refresh/only-export-components -- the lazy page belongs to the router that loads it.
const CalendarPage = lazy(() => import('@/features/calendar/CalendarPage').then((m) => ({ default: m.CalendarPage })))

const accounts = SECTIONS.accounts
const aiProviders = SECTIONS.ai
const contactsSection = SECTIONS.contacts

/** The pages inside the shell. Each one that is not top level carries its breadcrumb trail in `handle`. */
export const pageRoutes: RouteObject[] = [
  { index: true, element: <HomePage /> },
  { path: 'profile', element: <ProfilePage /> },
  { path: 'notifications', element: <NotificationsPage /> },
  { path: 'delegations', element: <DelegationsPage /> },
  { path: 'accounts', element: <AccountsPage /> },
  { path: 'compose', element: <DraftsPage /> },
  { path: 'queue', element: <QueuePage /> },
  {
    path: 'calendar',
    element: (
      <Suspense fallback={<Loading />}>
        <CalendarPage />
      </Suspense>
    ),
    errorElement: <PageLoadError />,
  },
  { path: 'history', element: <HistoryPage /> },
  { path: 'publish-jobs/:id', element: <PublishJobPage />, handle: { Trail: PublishJobTrail } satisfies TrailHandle },
  { path: 'compose/:postId', element: <ComposerRoute />, handle: { Trail: PostTrail } satisfies TrailHandle },
  { path: 'media', element: <MediaPage /> },
  { path: 'campaigns', element: <CampaignsPage /> },
  { path: 'contacts', element: <ContactsPage /> },
  { path: 'contacts/lists', element: <ListsPage /> },
  { path: 'contacts/suppressions', element: <SuppressionsPage /> },
  { path: 'contacts/:id', element: <ContactPage />, handle: { Trail: ContactTrail } satisfies TrailHandle },
  { path: 'brand', element: <BrandProfilePage /> },
  {
    path: 'oauth-done',
    element: <OAuthDonePage />,
    handle: { trail: [accounts, { label: 'accounts:crumb.connecting' }] } satisfies TrailHandle,
  },
  {
    element: <RequireOwn />,
    children: [
      {
        path: 'accounts/connect',
        element: <ConnectPage />,
        handle: { trail: [accounts, { label: 'accounts:crumb.connect' }] } satisfies TrailHandle,
      },
      {
        path: 'accounts/connect/:platform',
        element: <ConnectPage />,
        handle: { Trail: ConnectPlatformTrail } satisfies TrailHandle,
      },
      {
        path: 'setup',
        element: <SetupWizard />,
        handle: { trail: [{ label: 'setup:crumb' }] } satisfies TrailHandle,
      },
      {
        path: 'accounts/import',
        element: <ImportPage />,
        handle: { trail: [accounts, { label: 'accounts:crumb.import' }] } satisfies TrailHandle,
      },
      {
        path: 'contacts/import',
        element: <ImportContactsPage />,
        handle: { trail: [contactsSection, { label: 'contacts:crumb.import' }] } satisfies TrailHandle,
      },
    ],
  },
  {
    element: <RequireAi />,
    children: [
      { path: 'ai', element: <ProvidersPage /> },
      {
        element: <RequireOwn />,
        children: [
          {
            path: 'ai/new',
            element: <AddProviderPage />,
            handle: { trail: [aiProviders, { label: 'ai:crumb.add' }] } satisfies TrailHandle,
          },
          {
            path: 'ai/history',
            element: <AiHistoryPage />,
            handle: { trail: [aiProviders, { label: 'ai:crumb.history' }] } satisfies TrailHandle,
          },
          { path: 'ai/:id', element: <ProviderPage />, handle: { Trail: ProviderTrail } satisfies TrailHandle },
        ],
      },
    ],
  },
  {
    path: 'accounts/groups',
    element: <TargetGroupsPage />,
    handle: { trail: [accounts, { label: 'accounts:crumb.groups' }] } satisfies TrailHandle,
  },
  { path: 'accounts/:id', element: <AccountDetailPage />, handle: { Trail: AccountTrail } satisfies TrailHandle },
  {
    element: <RequireAdmin />,
    children: [
      { path: 'users', element: <UsersPage /> },
      { path: 'audit', element: <AuditPage /> },
      { path: 'admin/platforms', element: <PlatformsPage /> },
      { path: 'admin/publishing', element: <PublishingPage /> },
      { path: 'jobs', element: <JobsDashboard /> },
      { path: 'jobs/list', element: <JobsList /> },
      { path: 'jobs/recurring', element: <RecurringPage /> },
      { path: 'jobs/:id', element: <JobDetailPage />, handle: { Trail: JobTrail } satisfies TrailHandle },
    ],
  },
  // Last: any other address inside the shell names no page.
  { path: '*', element: <NotFoundPage />, handle: { trail: [{ label: 'notFound.crumb' }] } satisfies TrailHandle },
]

export function createRouter() {
  return createBrowserRouter([
    { path: '/login', element: <LoginPage /> },
    { path: '/auth/callback', element: <CallbackPage /> },
    {
      element: <RequireSession />,
      children: [
        {
          element: <Gate />,
          children: [
            {
              element: <WorkspaceProvider />,
              children: [
                {
                  element: <Shell />,
                  children: [...pageRoutes],
                },
              ],
            },
          ],
        },
      ],
    },
  ])
}
