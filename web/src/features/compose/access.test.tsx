import { screen, waitFor, within } from '@testing-library/react'
import { http, HttpResponse } from 'msw'
import type { RouteObject } from 'react-router'
import { AccountDetailPage } from '@/features/accounts/AccountDetailPage'
import { AddProviderPage } from '@/features/ai/AddProviderPage'
import { HistoryPage as AiHistoryPage } from '@/features/ai/HistoryPage'
import { ProviderPage } from '@/features/ai/ProviderPage'
import { ProvidersPage } from '@/features/ai/ProvidersPage'
import { RequireAi } from '@/features/ai/RequireAi'
import { BrandProfilePage } from '@/features/brand/BrandProfilePage'
import { CampaignsPage } from '@/features/campaigns/CampaignsPage'
import { ContactPage } from '@/features/contacts/ContactPage'
import { ContactsPage } from '@/features/contacts/ContactsPage'
import { contactFixture, listFixture, mockContacts, suppressionFixture } from '@/features/contacts/contactsServer'
import { ImportContactsPage } from '@/features/contacts/import/ImportContactsPage'
import { ListsPage } from '@/features/contacts/ListsPage'
import { SuppressionsPage } from '@/features/contacts/SuppressionsPage'
import { documentFixture, emailPost, mockEmailServer, shop } from '@/features/email/emailServer'
import { HomePage } from '@/features/home/HomePage'
import { MediaPage } from '@/features/media/MediaPage'
import { PublishJobPage } from '@/features/queue/PublishJobPage'
import { QueuePage } from '@/features/queue/QueuePage'
import { SetupWizard } from '@/features/setup/SetupWizard'
import {
  accountFixture,
  API,
  delegatedWorkspaceFixture,
  meFixture,
  ownWorkspaceFixture,
  platformFixture,
  postFixture,
  preferencesFixture,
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
import { useAiAvailable } from '@/features/ai/queries'
import { ComposerRoute } from './ComposerPage'

/** The composer, with what it knows of AI on the server: `true`, `false`, or blank while the presets load. */
function ComposerWithAiProbe() {
  const available = useAiAvailable()
  return (
    <>
      <ComposerRoute />
      <p data-testid="ai-known">{available === undefined ? '' : String(available)}</p>
    </>
  )
}

/** Waits until the composer knows whether the server has AI: anything AI shows has been drawn by then. */
async function aiKnown(expected: boolean) {
  await waitFor(() => {
    expect(screen.getByTestId('ai-known')).toHaveTextContent(String(expected))
  })
}
import { DraftsPage } from './DraftsPage'

type Who = 'owner' | 'view' | 'edit' | 'publish' | 'limited'

const OWNER = 'owner-1'
const workspaceFor = (who: Who, limit: string[] = ['a1']) =>
  who === 'owner'
    ? { workspaces: [ownWorkspaceFixture()] }
    : {
        actAs: OWNER,
        workspaces: [
          ownWorkspaceFixture(),
          delegatedWorkspaceFixture(
            OWNER,
            who === 'limited'
              ? { level: 'publish', all_accounts: false, account_ids: limit }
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
  /** The accounts a limited delegate reaches; `a1` when left out. */
  limit?: string[]
  actions: Record<string, Action>
}

type RoleName = Parameters<typeof screen.queryAllByRole>[0]

interface Action {
  name: string | RegExp
  /** A role to look up by name (a button when left out), or `label` for a control found by its label. */
  role?: RoleName | 'label'
  /** Where the control must be there. */
  who: Record<Who, boolean>
  /** Where a control that is there can be changed; read-only or disabled otherwise. Left out: not checked. */
  editable?: Record<Who, boolean>
}

/** A server with AI: the owner's view of one provider, or the delegate's names-and-models view of it. */
function mockAi(who: Who, name = 'Mine AI') {
  server.use(
    http.get(`${API}/api/v1/ai/presets`, () =>
      HttpResponse.json([aiPresetFixture({ key: 'hosted-one', name: 'Hosted One' })]),
    ),
    http.get(`${API}/api/v1/ai/providers`, () => {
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

const all = { owner: true, view: true, edit: true, publish: true, limited: true }

const listsSeed = [listFixture(), listFixture({ id: 'l2', name: 'Customers', members: 12 })]

function contactRows(): Row[] {
  return [
    {
      page: 'contacts',
      route: '/contacts',
      path: '/contacts',
      element: <ContactsPage />,
      mock: () => {
        mockContacts({ contacts: [contactFixture()], lists: listsSeed })
      },
      ready: () => screen.findByText('ada@example.com'),
      actions: {
        'read the contacts': { name: 'Contacts', role: 'table', who: all },
        search: { name: 'Search by email or name', role: 'searchbox', who: all },
        'filter by list': { name: 'List', role: 'combobox', who: all },
        'add a contact': { name: 'Add contact', who: editUp },
        export: { name: 'Export CSV', who: OWNER_ONLY },
        // The sub-navigation and the page each have an import link; either one is enough to count.
        import: { name: 'Import', role: 'link', who: OWNER_ONLY },
      },
    },
    {
      page: 'contacts of one list',
      route: '/contacts?list=l1',
      path: '/contacts',
      element: <ContactsPage />,
      mock: () => {
        mockContacts({ contacts: [contactFixture()], lists: listsSeed, members: { l1: ['c1'] } })
      },
      ready: () => screen.findByRole('heading', { name: /Members of/ }),
      actions: {
        'see the list heading': { name: /Members of/, role: 'heading', who: all },
        'clear the list': { name: 'Show all contacts', who: all },
        export: { name: 'Export CSV', who: OWNER_ONLY },
      },
    },
    {
      page: 'contact',
      route: '/contacts/c1',
      path: '/contacts/:id',
      element: <ContactPage />,
      mock: () => {
        mockContacts({ contacts: [contactFixture()], lists: listsSeed, members: { l1: ['c1'] } })
      },
      ready: () => screen.findByText('Newsletter'),
      actions: {
        'read the lists': { name: 'Lists', role: 'heading', who: all },
        edit: { name: 'Edit', who: editUp },
        'take out of a list': { name: 'Remove from Newsletter', who: editUp },
        'add to a list': { name: 'Add to a list', role: 'combobox', who: editUp },
        delete: { name: 'Delete contact', who: editUp },
      },
    },
    {
      page: 'contact lists',
      route: '/contacts/lists',
      path: '/contacts/lists',
      element: <ListsPage />,
      mock: () => {
        mockContacts({ lists: listsSeed })
      },
      ready: () => screen.findByRole('link', { name: 'Show the members of Newsletter' }),
      actions: {
        'open a list': { name: 'Show the members of Newsletter', role: 'link', who: all },
        'new list': { name: 'New list', who: editUp },
        rename: { name: 'Rename Newsletter', who: editUp },
        delete: { name: 'Delete Newsletter', who: editUp },
        import: { name: 'Import', role: 'link', who: OWNER_ONLY },
      },
    },
    {
      page: 'suppressions',
      route: '/contacts/suppressions',
      path: '/contacts/suppressions',
      element: <SuppressionsPage />,
      mock: () => {
        mockContacts({
          suppressions: [
            suppressionFixture(),
            suppressionFixture({ id: 's2', reason: 'unsubscribed', email: 'gone@example.com' }),
          ],
        })
      },
      ready: () => screen.findByText('bounce@example.com'),
      actions: {
        'read the list': { name: 'Do-not-email list', role: 'table', who: all },
        'remove a bounce': { name: 'Remove bounce@example.com from the list', who: OWNER_ONLY },
        // An address that stays on the list never offers Remove, to anyone.
        'remove an unsubscribe': {
          name: 'Remove gone@example.com from the list',
          who: { owner: false, view: false, edit: false, publish: false, limited: false },
        },
      },
    },
    {
      page: 'contact import',
      route: '/contacts/import',
      path: '/contacts/import',
      element: <ImportContactsPage />,
      routes: [{ element: <RequireOwn />, children: [{ path: '/contacts/import', element: <ImportContactsPage /> }] }],
      mock: () => {
        mockContacts({ lists: listsSeed })
      },
      ready: () => screen.findByText(new RegExp(`^(Import contacts|${OWNER_ONLY_TEXT})$`)),
      actions: {
        'choose the file': { name: 'CSV file', role: 'label', who: OWNER_ONLY },
      },
    },
    {
      page: 'sending domain check',
      route: '/accounts/a1',
      path: '/accounts/:id',
      element: <AccountDetailPage />,
      mock: () => {
        server.use(
          http.get(`${API}/api/v1/me`, () => HttpResponse.json(meFixture())),
          http.get(`${API}/api/v1/platforms`, () =>
            HttpResponse.json([
              platformFixture('p1', 'Mailer', { capabilities: ['sender_domain_check'], kind: 'direct' } as never),
            ]),
          ),
          http.get(`${API}/api/v1/platforms/:id/icon`, () => new Promise(() => undefined)),
          http.get(`${API}/api/v1/accounts/:id`, () =>
            HttpResponse.json(accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' })),
          ),
          http.get(`${API}/api/v1/accounts/:id/writing-style`, () =>
            HttpResponse.json({
              account_id: 'a1',
              id: null,
              tone: '',
              emoji: 'light',
              hashtags: 'few',
              language: null,
              notes: '',
              updated_at: null,
            }),
          ),
        )
      },
      ready: async () => {
        await screen.findByRole('heading', { name: 'Shop' })
        // The platform's name replaces its raw ID once the platform has loaded, which is what decides the section.
        await screen.findByText('Mailer')
      },
      actions: {
        'check the domain': { name: 'Check my domain', who: OWNER_ONLY },
        'read the heading': { name: 'Sending domain', role: 'heading', who: OWNER_ONLY },
      },
    },
  ]
}

/** The composer on a post that targets the newsletter account (`a3`); `a3` is inside the limited delegate's reach. */
const emailComposer = {
  route: '/compose/p1',
  path: '/compose/:postId',
  element: <ComposerRoute />,
  limit: ['a3'],
  mock: () => {
    mockEmailServer({ post: emailPost(documentFixture()) })
  },
  ready: async (who: Who) => {
    await screen.findByLabelText(/^Subject/)
    await screen.findByRole('list', { name: 'Email blocks' })
    // The audience and the account's capabilities have loaded once the list checkboxes are there.
    await screen.findByRole('checkbox', { name: /^Customers/ })
    if (who !== 'view') await screen.findByRole('heading', { name: 'Preview' })
  },
}

function emailRows(): Row[] {
  return [
    {
      ...emailComposer,
      page: 'email editor',
      actions: {
        'write the subject': { name: /^Subject/, role: 'textbox', who: all, editable: editUp },
        'write the preview text': { name: /^Preview text/, role: 'textbox', who: all, editable: editUp },
        'add a block': { name: 'Add block', who: editUp },
        'save the draft': { name: 'Save draft', who: editUp },
      },
    },
    {
      ...emailComposer,
      page: 'email audience picker',
      actions: {
        'see the audience': { name: 'Audience', role: 'region', who: all },
        'pick a list': { name: /^Newsletter/, role: 'checkbox', who: all, editable: editUp },
        'pick another list': { name: /^Customers/, role: 'checkbox', who: all, editable: editUp },
      },
    },
    {
      ...emailComposer,
      page: 'email preview and test send',
      actions: {
        // The preview route needs `edit`, so a view delegate never sees the section or asks for it.
        preview: { name: 'Preview', role: 'heading', who: editUp },
        'choose the width': { name: 'Preview width', role: 'radiogroup', who: editUp },
        // The test goes to the owner's own address, so it is the owner's alone.
        'send a test': { name: 'Send a test to me', who: OWNER_ONLY },
      },
    },
  ]
}

/** The setup wizard and the home checklist: first-run help for the owner of a workspace. */
function mockSetup() {
  server.use(
    http.get(`${API}/api/v1/me`, () => HttpResponse.json(meFixture())),
    http.get(`${API}/api/v1/me/preferences`, () => HttpResponse.json(preferencesFixture({ setup_completed_at: null }))),
    http.get(`${API}/api/v1/brand-profile`, () =>
      HttpResponse.json({
        id: null,
        description: '',
        audience: '',
        offerings: '',
        avoid_words: [],
        examples: [],
        default_language: null,
      }),
    ),
    http.get(`${API}/api/v1/accounts`, () => HttpResponse.json({ data: [], page: 1, page_size: 1, total: 0 })),
    http.get(`${API}/api/v1/platforms`, () => HttpResponse.json([])),
  )
}

function setupRows(): Row[] {
  return [
    {
      page: 'setup wizard',
      route: '/setup',
      path: '/setup',
      element: <SetupWizard />,
      routes: [{ element: <RequireOwn />, children: [{ path: '/setup', element: <SetupWizard /> }] }],
      mock: mockSetup,
      ready: async (who) => {
        await screen.findByText(new RegExp(`^(Set up postit|${OWNER_ONLY_TEXT})$`))
        if (who === 'owner') await screen.findByRole('button', { name: 'Next' })
      },
      actions: {
        next: { name: 'Next', who: OWNER_ONLY },
        skip: { name: 'Skip setup', who: OWNER_ONLY },
      },
    },
    {
      page: 'setup checklist on home',
      route: '/',
      path: '/',
      element: <HomePage />,
      mock: mockSetup,
      ready: async (who) => {
        // The greeting names the user once `me` has loaded.
        await screen.findByRole('heading', { level: 1, name: /Test/ })
        // The queue card has read the preferences and the queue, which load with the checklist's own queries.
        await screen.findByText('Nothing is scheduled.')
        if (who === 'owner') await screen.findByRole('button', { name: 'Dismiss' })
      },
      actions: {
        'see the checklist': { name: 'Finish setting up', role: 'heading', who: OWNER_ONLY },
        dismiss: { name: 'Dismiss', who: OWNER_ONLY },
      },
    },
  ]
}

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
    element: <ComposerWithAiProbe />,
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
      await aiKnown(true)
      // A caller who cannot write never asks for providers; everyone else waits for the panel and the switch.
      if (who !== 'view') await screen.findByRole('button', { name: 'Let AI write it' })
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
  ...contactRows(),
  ...emailRows(),
  ...setupRows(),
]

const WHO: Who[] = ['owner', 'view', 'edit', 'publish', 'limited']

describe.each(rows)('$page page', (row) => {
  it.each(WHO)('shows each gated action exactly to those who may use it: %s', async (who) => {
    row.mock(who)
    renderRouted(row.routes ?? [{ path: row.path, element: row.element }], {
      route: row.route,
      ...workspaceFor(who, row.limit),
    })
    await row.ready(who)

    for (const [label, action] of Object.entries(row.actions)) {
      const found =
        action.role === 'label'
          ? screen.queryAllByLabelText(action.name)
          : screen.queryAllByRole(action.role ?? 'button', { name: action.name })
      expect(found.length > 0, `${label} for ${who}`).toBe(action.who[who])
      if (action.editable && found.length > 0) {
        const control = found[0] as HTMLInputElement
        const locked = control.disabled || control.readOnly || control.getAttribute('aria-disabled') === 'true'
        expect(!locked, `${label} is editable for ${who}`).toBe(action.editable[who])
      }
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
    renderRouted([{ path: '/compose/:postId', element: <ComposerWithAiProbe /> }], {
      route: '/compose/p1?mode=ai',
      ...workspaceFor(who),
    })
    await screen.findByLabelText('What do you want to say?')
    await aiKnown(false)
    expect(screen.queryByRole('button', { name: 'Write with AI' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Let AI write it' })).toBeNull()
    expect(screen.queryByLabelText('What should the posts be about?')).toBeNull()
  })
})

// The server lists only the accounts in a delegate's limit, so an account outside it is not offered anywhere in the
// composer, and nothing asks for its preview.
describe("the email account outside a limited delegate's reach", () => {
  it('the client offers only the accounts the server lists: no editor, preview, test send, or target', async () => {
    const s = mockEmailServer({ post: emailPost(documentFixture()) })
    server.use(http.get(`${API}/api/v1/accounts`, () => HttpResponse.json({ ...empty, data: [shop], total: 1 })))
    renderRouted([{ path: '/compose/:postId', element: <ComposerRoute /> }], {
      route: '/compose/p1',
      ...workspaceFor('limited', ['a1']),
    })
    await screen.findByLabelText('What do you want to say?')
    await screen.findByRole('checkbox', { name: /Shop/ })

    expect(screen.queryByText('Newsletter')).toBeNull()
    expect(screen.queryByRole('checkbox', { name: /Newsletter/ })).toBeNull()
    expect(screen.queryByLabelText(/^Subject/)).toBeNull()
    expect(screen.queryByRole('heading', { name: 'Preview' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Send a test to me' })).toBeNull()
    expect(s.preview.calls).toHaveLength(0)
  })

  it('a limited delegate with the account in reach gets the preview but never the test send', async () => {
    const s = mockEmailServer({ post: emailPost(documentFixture()) })
    renderRouted([{ path: '/compose/:postId', element: <ComposerRoute /> }], {
      route: '/compose/p1',
      ...workspaceFor('limited', ['a3']),
    })
    expect(await screen.findByRole('heading', { name: 'Preview' })).toBeInTheDocument()
    await waitFor(() => {
      expect(s.preview.calls).toHaveLength(1)
    })
    expect(screen.queryByRole('button', { name: 'Send a test to me' })).toBeNull()
  })

  it('a view delegate never asks for a preview', async () => {
    const s = mockEmailServer({ post: emailPost(documentFixture()) })
    renderRouted([{ path: '/compose/:postId', element: <ComposerRoute /> }], {
      route: '/compose/p1',
      ...workspaceFor('view'),
    })
    await screen.findByLabelText(/^Subject/)
    await screen.findByRole('checkbox', { name: /^Customers/ })
    expect(s.preview.calls).toHaveLength(0)
  })
})
