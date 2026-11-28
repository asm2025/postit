import { screen, waitFor, within } from '@testing-library/react'
import { http, HttpResponse } from 'msw'
import type { RouteObject } from 'react-router'
import { AddProviderPage } from '@/features/ai/AddProviderPage'
import { HistoryPage as AiHistoryPage } from '@/features/ai/HistoryPage'
import { ProviderPage } from '@/features/ai/ProviderPage'
import { ProvidersPage } from '@/features/ai/ProvidersPage'
import { RequireAi } from '@/features/ai/RequireAi'
import { BrandProfilePage } from '@/features/brand/BrandProfilePage'
import { CampaignsPage } from '@/features/campaigns/CampaignsPage'
import { MediaPage } from '@/features/media/MediaPage'
import { PublishJobPage } from '@/features/queue/PublishJobPage'
import { QueuePage } from '@/features/queue/QueuePage'
import {
  accountFixture,
  API,
  delegatedWorkspaceFixture,
  meFixture,
  ownWorkspaceFixture,
  platformFixture,
  postFixture,
} from '@/test/fixtures'
import {
  aiDelegateProviderFixture,
  aiGenerationFixture,
  aiOwnerProviderFixture,
  aiPresetFixture,
} from '@/test/aiFixtures'
import { deliveryFixture, jobFixture, mockJobServer } from '@/test/jobsServer'
import { mockPostsServer } from '@/test/postsServer'
import { renderRouted } from '@/test/render'
import { server } from '@/test/server'
import { mediaFixture } from '@/test/uploadServer'
import { RequireOwn } from '@/workspace/RequireOwn'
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
  /** Sets up the server; the AI routes answer by who asks (a delegate sees names and models only). */
  mock: (who: Who) => void
  /** Waits for the page to be ready. */
  ready: (who: Who) => Promise<unknown>
  /** The route tree, for a page that sits under the AI and owner-only gates. */
  routes?: RouteObject[]
  actions: Record<string, { name: string | RegExp; role?: 'button' | 'link' | 'table'; who: Record<Who, boolean> }>
}

/** What the AI routes were asked, so a page can wait for the answers that decide what it shows. */
const aiAsked = { presets: false, providers: false }

/** A server with AI: the owner's view of one provider, or the delegate's names-and-models view of it. */
function mockAi(who: Who, name = 'Mine AI') {
  aiAsked.presets = false
  aiAsked.providers = false
  server.use(
    http.get(`${API}/api/v1/ai/presets`, () => {
      aiAsked.presets = true
      return HttpResponse.json([aiPresetFixture({ key: 'hosted-one', name: 'Hosted One' })])
    }),
    http.get(`${API}/api/v1/ai/providers`, () => {
      aiAsked.providers = true
      return HttpResponse.json([
        who === 'owner' ? aiOwnerProviderFixture({ id: 'p-1', name }) : aiDelegateProviderFixture({ id: 'p-1', name }),
      ])
    }),
    http.get(`${API}/api/v1/ai/providers/p-1`, () => HttpResponse.json(aiOwnerProviderFixture({ id: 'p-1', name }))),
    http.get(`${API}/api/v1/ai/generations`, () =>
      HttpResponse.json({ data: [aiGenerationFixture()], page: 1, page_size: 20, total: 1 }),
    ),
    http.get(`${API}/api/v1/me`, () => HttpResponse.json(meFixture())),
    http.get(`${API}/api/v1/delegations`, () => HttpResponse.json({ data: [], page: 1, page_size: 100, total: 0 })),
  )
}

const OWNER_ONLY = { owner: true, view: false, edit: false, publish: false, limited: false }
const OWNER_ONLY_TEXT = 'Only the workspace owner can do this'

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
    mock: (who) => {
      mockPostsServer({
        post: postFixture({ id: 'p1', targets: ['a1'], has_live_history: true }),
        accounts,
        platforms: [platformFixture('p1', 'Chirper')],
      })
      mockAi(who)
    },
    ready: async (who) => {
      await screen.findByLabelText('What do you want to say?')
      await waitFor(() => {
        expect(aiAsked.presets).toBe(true)
      })
      // A caller who cannot write never asks for providers; everyone else waits for the panel and the switch.
      if (who === 'view') await new Promise((resolve) => setTimeout(resolve, 30))
      else await screen.findByRole('button', { name: 'Let AI write it' })
    },
    actions: {
      'edit the text': { name: 'Add files', who: editUp },
      'write with AI': { name: 'Write with AI', who: editUp },
      'let AI write it': { name: 'Let AI write it', who: editUp },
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
  {
    page: 'AI providers',
    route: '/ai',
    path: '/ai',
    element: <ProvidersPage />,
    routes: [{ element: <RequireAi />, children: [{ path: '/ai', element: <ProvidersPage /> }] }],
    mock: (who) => {
      mockAi(who)
    },
    ready: async (who) => {
      await screen.findByRole('heading', { name: 'AI providers' })
      // A view caller is told it needs edit access instead; everyone else waits for the list.
      if (who !== 'view') await screen.findByRole('table', { name: 'AI providers' })
    },
    actions: {
      'see the providers': { name: 'AI providers', role: 'table', who: { ...editUp, view: false } },
      'add a provider': { name: 'Add provider', role: 'link', who: OWNER_ONLY },
      'read the history': { name: 'Generation history', role: 'link', who: OWNER_ONLY },
    },
  },
  {
    page: 'AI add provider',
    route: '/ai/new',
    path: '/ai/new',
    element: <AddProviderPage />,
    routes: [
      {
        element: <RequireAi />,
        children: [{ element: <RequireOwn />, children: [{ path: '/ai/new', element: <AddProviderPage /> }] }],
      },
    ],
    mock: (who) => {
      mockAi(who)
    },
    ready: () => screen.findByText(new RegExp(`^(Add an AI provider|${OWNER_ONLY_TEXT})$`)),
    actions: { 'choose a preset': { name: 'Choose Hosted One', who: OWNER_ONLY } },
  },
  {
    page: 'AI provider',
    route: '/ai/p-1',
    path: '/ai/:id',
    element: <ProviderPage />,
    routes: [
      {
        element: <RequireAi />,
        children: [{ element: <RequireOwn />, children: [{ path: '/ai/:id', element: <ProviderPage /> }] }],
      },
    ],
    mock: (who) => {
      mockAi(who)
    },
    ready: () => screen.findByText(new RegExp(`^(Mine AI|${OWNER_ONLY_TEXT})$`)),
    actions: {
      'test the connection': { name: 'Test connection', who: OWNER_ONLY },
      'delete the provider': { name: 'Delete', who: OWNER_ONLY },
    },
  },
  {
    page: 'AI history',
    route: '/ai/history',
    path: '/ai/history',
    element: <AiHistoryPage />,
    routes: [
      {
        element: <RequireAi />,
        children: [{ element: <RequireOwn />, children: [{ path: '/ai/history', element: <AiHistoryPage /> }] }],
      },
    ],
    mock: (who) => {
      mockAi(who)
    },
    ready: async (who) => {
      await screen.findByText(new RegExp(`^(Generation history|${OWNER_ONLY_TEXT})$`))
      if (who === 'owner') await screen.findByRole('table', { name: 'Generation history' })
    },
    actions: { 'read the history': { name: 'Generation history', role: 'table', who: OWNER_ONLY } },
  },
]

const WHO: Who[] = ['owner', 'view', 'edit', 'publish', 'limited']

describe.each(rows)('$page page', (row) => {
  it.each(WHO)('shows each gated action exactly to those who may use it: %s', async (who) => {
    row.mock(who)
    renderRouted(row.routes ?? [{ path: row.path, element: row.element }], { route: row.route, ...workspaceFor(who) })
    await row.ready(who)

    for (const [label, action] of Object.entries(row.actions)) {
      const found = screen.queryByRole(action.role ?? 'button', { name: action.name })
      expect(found !== null, `${label} for ${who}`).toBe(action.who[who])
    }
  })
})

describe('the job page, per delivery', () => {
  it('a limited delegate gets actions only on the deliveries in the limit', async () => {
    const row = rows.find((r) => r.page === 'job')
    row?.mock('limited')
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

// A server built without the `ai` feature answers every `/ai` route with 404; the app then shows no AI
// anywhere: no page, no panel, no mode switch.
describe.each(WHO)('on a server without AI (%s)', (who) => {
  it.each(['/ai', '/ai/new', '/ai/p-1', '/ai/history'])('%s is not found', async (route) => {
    // The default test server answers the presets route with 404, as such a server does.
    renderRouted(
      [
        {
          element: <RequireAi />,
          children: [
            { path: '/ai', element: <ProvidersPage /> },
            {
              element: <RequireOwn />,
              children: [
                { path: '/ai/new', element: <AddProviderPage /> },
                { path: '/ai/:id', element: <ProviderPage /> },
                { path: '/ai/history', element: <AiHistoryPage /> },
              ],
            },
          ],
        },
      ],
      { route, ...workspaceFor(who) },
    )
    expect(await screen.findByText('AI drafting is not available on this server.')).toBeInTheDocument()
  })

  it('the composer has no AI panel and no switch, and ignores ?mode=ai', async () => {
    mockPostsServer({
      post: postFixture({ id: 'p1', targets: ['a1'] }),
      accounts,
      platforms: [platformFixture('p1', 'Chirper')],
    })
    renderRouted([{ path: '/compose/:postId', element: <ComposerRoute /> }], {
      route: '/compose/p1?mode=ai',
      ...workspaceFor(who),
    })
    await screen.findByLabelText('What do you want to say?')
    await new Promise((resolve) => setTimeout(resolve, 30))
    expect(screen.queryByRole('button', { name: 'Write with AI' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Let AI write it' })).toBeNull()
    expect(screen.queryByLabelText('What should the posts be about?')).toBeNull()
  })
})
