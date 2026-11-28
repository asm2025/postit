import { createBrowserRouter } from 'react-router'
import { Shell } from '@/components/Shell'
import { CallbackPage } from '@/features/me/CallbackPage'
import { Gate, RequireAdmin, RequireSession } from '@/features/me/Gate'
import { LoginPage } from '@/features/me/LoginPage'
import { ProfilePage } from '@/features/me/ProfilePage'
import { PlatformsPage } from '@/features/admin/PlatformsPage'
import { PublishingPage } from '@/features/admin/PublishingPage'
import { AuditPage } from '@/features/audit/AuditPage'
import { DelegationsPage } from '@/features/delegations/DelegationsPage'
import { AccountDetailPage } from '@/features/accounts/AccountDetailPage'
import { OAuthDonePage } from '@/features/accounts/connect/OAuthDonePage'
import { ConnectPage } from '@/features/accounts/connect/ConnectPage'
import { ImportPage } from '@/features/accounts/import/ImportPage'
import { AccountsPage } from '@/features/accounts/AccountsPage'
import { AddProviderPage } from '@/features/ai/AddProviderPage'
import { HistoryPage as AiHistoryPage } from '@/features/ai/HistoryPage'
import { ProvidersPage } from '@/features/ai/ProvidersPage'
import { ProviderPage } from '@/features/ai/ProviderPage'
import { RequireAi } from '@/features/ai/RequireAi'
import { TargetGroupsPage } from '@/features/accounts/TargetGroupsPage'
import { HomePage } from '@/features/home/HomePage'
import { NotificationsPage } from '@/features/notifications/NotificationsPage'
import { ComposerRoute } from '@/features/compose/ComposerPage'
import { DraftsPage } from '@/features/compose/DraftsPage'
import { PublishJobPage } from '@/features/queue/PublishJobPage'
import { HistoryPage } from '@/features/queue/HistoryPage'
import { QueuePage } from '@/features/queue/QueuePage'
import { BrandProfilePage } from '@/features/brand/BrandProfilePage'
import { CampaignsPage } from '@/features/campaigns/CampaignsPage'
import { MediaPage } from '@/features/media/MediaPage'
import { JobDetailPage } from '@/features/jobs/JobDetailPage'
import { JobsDashboard } from '@/features/jobs/JobsDashboard'
import { JobsList } from '@/features/jobs/JobsList'
import { RecurringPage } from '@/features/jobs/RecurringPage'
import { UsersPage } from '@/features/users/UsersPage'
import { RequireOwn } from '@/workspace/RequireOwn'
import { WorkspaceProvider } from '@/workspace/WorkspaceProvider'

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
                  children: [
                    { index: true, element: <HomePage /> },
                    { path: 'profile', element: <ProfilePage /> },
                    { path: 'notifications', element: <NotificationsPage /> },
                    { path: 'delegations', element: <DelegationsPage /> },
                    { path: 'accounts', element: <AccountsPage /> },
                    { path: 'compose', element: <DraftsPage /> },
                    { path: 'queue', element: <QueuePage /> },
                    { path: 'history', element: <HistoryPage /> },
                    { path: 'publish-jobs/:id', element: <PublishJobPage /> },
                    { path: 'compose/:postId', element: <ComposerRoute /> },
                    { path: 'media', element: <MediaPage /> },
                    { path: 'campaigns', element: <CampaignsPage /> },
                    { path: 'brand', element: <BrandProfilePage /> },
                    { path: 'oauth-done', element: <OAuthDonePage /> },
                    {
                      element: <RequireOwn />,
                      children: [
                        { path: 'accounts/connect', element: <ConnectPage /> },
                        { path: 'accounts/connect/:platform', element: <ConnectPage /> },
                        { path: 'accounts/import', element: <ImportPage /> },
                      ],
                    },
                    {
                      element: <RequireAi />,
                      children: [
                        { path: 'ai', element: <ProvidersPage /> },
                        {
                          element: <RequireOwn />,
                          children: [
                            { path: 'ai/new', element: <AddProviderPage /> },
                            { path: 'ai/history', element: <AiHistoryPage /> },
                            { path: 'ai/:id', element: <ProviderPage /> },
                          ],
                        },
                      ],
                    },
                    { path: 'accounts/groups', element: <TargetGroupsPage /> },
                    { path: 'accounts/:id', element: <AccountDetailPage /> },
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
                        { path: 'jobs/:id', element: <JobDetailPage /> },
                      ],
                    },
                  ],
                },
              ],
            },
          ],
        },
      ],
    },
  ])
}
