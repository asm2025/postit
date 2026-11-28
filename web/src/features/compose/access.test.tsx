import { screen, within } from '@testing-library/react'
import { http, HttpResponse } from 'msw'
import { BrandProfilePage } from '@/features/brand/BrandProfilePage'
import { CampaignsPage } from '@/features/campaigns/CampaignsPage'
import { MediaPage } from '@/features/media/MediaPage'
import { PublishJobPage } from '@/features/queue/PublishJobPage'
import { QueuePage } from '@/features/queue/QueuePage'
import {
  accountFixture,
  API,
  delegatedWorkspaceFixture,
  ownWorkspaceFixture,
  platformFixture,
  postFixture,
} from '@/test/fixtures'
import { deliveryFixture, jobFixture, mockJobServer } from '@/test/jobsServer'
import { mockPostsServer } from '@/test/postsServer'
import { renderRouted } from '@/test/render'
import { server } from '@/test/server'
import { mediaFixture } from '@/test/uploadServer'
import { ComposerRoute } from './ComposerPage'
import { DraftsPage } from './DraftsPage'

type Who = 'owner' | 'view' | 'edit' | 'publish' | 'limited'

const OWNER = 'owner-1'
const workspaceFor = (who: Who) =>
  who === 'owner'
    ? { workspaces: [ownWorkspaceFixture()] }
    : {
        actAs: OWNER,
        workspaces: [
          ownWorkspaceFixture(),
          delegatedWorkspaceFixture(
            OWNER,
            who === 'limited'
              ? { level: 'publish', all_accounts: false, account_ids: ['a1'] }
              : { level: who === 'view' ? 'view' : who === 'edit' ? 'edit' : 'publish' },
          ),
        ],
      }

const accounts = [
  accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' }),
  accountFixture({ id: 'a2', display_name: 'Café', platform: 'p1' }),
]

/** Who may do what, per page, by the spec's "Access gating": `true` where the action must be there. */
interface Row {
  page: string
  route: string
  path: string
  element: React.ReactElement
  mock: () => void
  /** Waits for the page to be ready. */
  ready: () => Promise<unknown>
  actions: Record<string, { name: string | RegExp; role?: 'button' | 'link'; who: Record<Who, boolean> }>
}

const editUp = { owner: true, view: false, edit: true, publish: true, limited: true }
const publishUp = { owner: true, view: false, edit: false, publish: true, limited: true }

const empty = { data: [], page: 1, page_size: 20, total: 0 }

const rows: Row[] = [
  {
    page: 'drafts',
    route: '/compose',
    path: '/compose',
    element: <DraftsPage />,
    mock: () => {
      mockPostsServer({ post: postFixture({ id: 'p1' }), accounts, platforms: [platformFixture('p1', 'Chirper')] })
    },
    ready: () => screen.findByRole('link', { name: 'Hello' }),
    actions: { 'New post': { name: 'New post', role: 'link', who: editUp } },
  },
  {
    page: 'composer',
    route: '/compose/p1',
    path: '/compose/:postId',
    element: <ComposerRoute />,
    mock: () => {
      mockPostsServer({
        post: postFixture({ id: 'p1', targets: ['a1'], has_live_history: true }),
        accounts,
        platforms: [platformFixture('p1', 'Chirper')],
      })
    },
    ready: () => screen.findByLabelText('What do you want to say?'),
    actions: {
      'edit the text': { name: 'Add files', who: editUp },
      publish: { name: 'Publish', who: editUp },
      // The post has live history, so deleting it needs `publish` whatever its status.
      delete: { name: 'Delete', who: publishUp },
    },
  },
  {
    page: 'media',
    route: '/media',
    path: '/media',
    element: <MediaPage />,
    mock: () => {
      server.use(
        http.get(`${API}/api/v1/media/usage`, () => HttpResponse.json({ used_bytes: 1, quota_bytes: 0 })),
        http.get(`${API}/api/v1/media`, () =>
          HttpResponse.json({ data: [mediaFixture({ has_thumbnail: false })], page: 1, page_size: 20, total: 1 }),
        ),
      )
    },
    ready: () => screen.findByRole('button', { name: 'a.png' }),
    actions: { upload: { name: 'Upload', who: editUp } },
  },
  {
    page: 'brand',
    route: '/brand',
    path: '/brand',
    element: <BrandProfilePage />,
    mock: () => {
      server.use(
        http.get(`${API}/api/v1/brand-profile`, () =>
          HttpResponse.json({ description: 'We bake', audience: '', offerings: '', avoid_words: [], examples: [] }),
        ),
      )
    },
    ready: () => screen.findByLabelText('What your business does'),
    actions: { save: { name: 'Save', who: editUp } },
  },
  {
    page: 'campaigns',
    route: '/campaigns',
    path: '/campaigns',
    element: <CampaignsPage />,
    mock: () => {
      server.use(http.get(`${API}/api/v1/campaigns`, () => HttpResponse.json(empty)))
    },
    ready: () => screen.findByText('No campaigns yet.'),
    actions: { create: { name: 'New campaign', who: editUp } },
  },
  {
    page: 'queue',
    route: '/queue',
    path: '/queue',
    element: <QueuePage />,
    mock: () => {
      server.use(
        http.get(`${API}/api/v1/publish-jobs`, () => HttpResponse.json(empty)),
        http.get(`${API}/api/v1/accounts`, () => HttpResponse.json({ ...empty, page_size: 100 })),
        http.get(`${API}/api/v1/campaigns`, () => HttpResponse.json(empty)),
        http.get(`${API}/api/v1/platforms`, () => HttpResponse.json([])),
      )
    },
    ready: () => screen.findByText('Nothing is waiting to go out.'),
    actions: { compose: { name: 'Compose a post', role: 'link', who: editUp } },
  },
  {
    page: 'job',
    route: '/publish-jobs/j1',
    path: '/publish-jobs/:id',
    element: <PublishJobPage />,
    mock: () => {
      mockJobServer({
        accounts,
        job: jobFixture({
          status: 'scheduled',
          scheduled_at: '2036-06-01T09:30:00Z',
          account_ids: ['a1', 'a2'],
          deliveries: [
            deliveryFixture({ id: 'd1', account_id: 'a1', state: 'failed' }),
            deliveryFixture({ id: 'd2', account_id: 'a2', state: 'failed' }),
          ],
        }),
      })
    },
    ready: () => screen.findByText('Shop'),
    actions: {
      'change the time': {
        name: 'Change the time',
        who: { owner: true, view: false, edit: false, publish: true, limited: false },
      },
      'cancel job': {
        name: 'Cancel job',
        who: { owner: true, view: false, edit: false, publish: true, limited: false },
      },
    },
  },
]

const WHO: Who[] = ['owner', 'view', 'edit', 'publish', 'limited']

describe.each(rows)('$page page', (row) => {
  it.each(WHO)('shows each gated action exactly to those who may use it: %s', async (who) => {
    row.mock()
    renderRouted([{ path: row.path, element: row.element }], { route: row.route, ...workspaceFor(who) })
    await row.ready()

    for (const [label, action] of Object.entries(row.actions)) {
      const found = screen.queryByRole(action.role ?? 'button', { name: action.name })
      expect(found !== null, `${label} for ${who}`).toBe(action.who[who])
    }
  })
})

describe('the job page, per delivery', () => {
  it('a limited delegate gets actions only on the deliveries in the limit', async () => {
    const row = rows.find((r) => r.page === 'job')
    row?.mock()
    renderRouted([{ path: '/publish-jobs/:id', element: <PublishJobPage /> }], {
      route: '/publish-jobs/j1',
      ...workspaceFor('limited'),
    })
    await screen.findByText('Shop')

    const shop = screen.getByText('Shop').closest('li') as HTMLElement
    const cafe = screen.getByText('Café').closest('li') as HTMLElement
    expect(within(shop).getByRole('button', { name: 'Try again' })).toBeInTheDocument()
    expect(within(cafe).queryByRole('button', { name: 'Try again' })).toBeNull()
  })
})
