import { act, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { Outlet } from 'react-router'
import { delegatedWorkspaceFixture, ownWorkspaceFixture, postFixture } from '@/test/fixtures'
import { http, HttpResponse } from 'msw'
import { API, meFixture } from '@/test/fixtures'
import { server } from '@/test/server'
import { mockPostsServer } from '@/test/postsServer'
import { renderRouted } from '@/test/render'
import { Shell } from '@/components/Shell'
import { pageRoutes } from '@/routes'
import { getActAs, setActAs } from '@/workspace/store'
import { WorkspaceSwitcher } from '@/workspace/WorkspaceSwitcher'
import { ComposerRoute } from './ComposerPage'
import { UNSAVED_DRAFT_KEY } from './ComposerProvider'
import { DraftsPage } from './DraftsPage'
import { emailPost, mockEmailServer } from '@/features/email/emailServer'

const routes = [
  {
    element: (
      <>
        <WorkspaceSwitcher />
        <Outlet />
      </>
    ),
    children: [
      { path: '/compose', element: <DraftsPage /> },
      { path: '/compose/:postId', element: <ComposerRoute /> },
    ],
  },
]

const textbox = () => screen.findByLabelText('What do you want to say?')
const here = (router: { state: { location: { pathname: string } } }) => router.state.location.pathname

beforeEach(() => {
  sessionStorage.clear()
})

describe('ComposerPage', () => {
  it('the first save creates the post and moves to its URL with the draft intact', async () => {
    const s = mockPostsServer()
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/compose/new' })

    await user.type(await textbox(), 'Hello world')
    await user.click(screen.getByRole('button', { name: 'Save draft' }))

    await waitFor(() => {
      expect(here(router)).toBe('/compose/p-new')
    })
    expect(s.calls.creates).toHaveLength(1)
    expect(s.calls.gets).toBe(0) // the answer to the POST is the post: no reload
    expect(screen.getByLabelText('What do you want to say?')).toHaveValue('Hello world')
    expect(await screen.findByText('All changes saved.')).toBeInTheDocument()

    // The same composer carries on: the next save patches with the ETag the POST answered.
    await user.type(screen.getByLabelText('What do you want to say?'), '!')
    await user.click(screen.getByRole('button', { name: 'Save draft' }))
    await waitFor(() => {
      expect(s.calls.patches).toHaveLength(1)
    })
    expect(s.calls.patches[0]).toMatchObject({ id: 'p-new', body: { text: 'Hello world!' } })
    expect(s.calls.patches[0]?.ifMatch).toMatch(/^"v1-/)
  })

  it('leaving with unsaved changes asks first', async () => {
    mockPostsServer()
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/compose/new' })
    await user.type(await textbox(), 'draft')

    await act(() => router.navigate('/compose'))
    const dialog = await screen.findByRole('alertdialog')
    expect(within(dialog).getByText('Leave without saving?')).toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Cancel' }))
    expect(here(router)).toBe('/compose/new')
    expect(screen.getByLabelText('What do you want to say?')).toHaveValue('draft')

    await act(() => router.navigate('/compose'))
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Leave' }))
    await waitFor(() => {
      expect(here(router)).toBe('/compose')
    })
  })

  describe('a post that is in another workspace', () => {
    const OWNER = '0000000a-0000-7000-8000-00000000000a'
    const workspaces = [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER)]
    const problem = { code: 'not_found', status: 404 }

    /** The post exists in the workspace of `owner` (null: the user's own) and nowhere else. */
    function postOf(owner: string | null) {
      mockPostsServer()
      server.use(
        http.get(`${API}/api/v1/posts/p-9`, ({ request }) =>
          request.headers.get('X-Postit-Act-As') === owner
            ? HttpResponse.json(postFixture({ id: 'p-9', text: 'Hers' }), { headers: { ETag: '"v1-x"' } })
            : HttpResponse.json(problem, { status: 404, headers: { 'Content-Type': 'application/problem+json' } }),
        ),
      )
    }

    it('offers the switch to the workspace the post is in, then opens it there', async () => {
      postOf(OWNER)
      const user = userEvent.setup()
      const { router } = renderRouted(routes, { route: '/compose/p-9', workspaces })

      expect(await screen.findByText("That post is in Olive Owner's workspace.")).toBeInTheDocument()
      expect(screen.queryByText('That post no longer exists.')).toBeNull()
      await user.click(screen.getByRole('button', { name: "Switch to Olive Owner's workspace" }))

      expect(await screen.findByDisplayValue('Hers')).toBeInTheDocument()
      expect(getActAs()).toBe(OWNER)
      expect(here(router)).toBe('/compose/p-9')
    })

    it('the switch adds no history entry: Back leaves the post', async () => {
      postOf(OWNER)
      const user = userEvent.setup()
      const { router } = renderRouted(routes, { route: '/compose', workspaces })
      await act(() => router.navigate('/compose/p-9'))

      await user.click(await screen.findByRole('button', { name: "Switch to Olive Owner's workspace" }))
      expect(await screen.findByDisplayValue('Hers')).toBeInTheDocument()

      await act(() => router.navigate(-1))
      expect(here(router)).toBe('/compose')
    })

    it('a grant that ended on a workspace it looked in leaves the active one alone', async () => {
      const ENDED = '0000000e-0000-7000-8000-00000000000e'
      mockPostsServer()
      server.use(
        http.get(`${API}/api/v1/posts/p-9`, ({ request }) =>
          request.headers.get('X-Postit-Act-As') === ENDED
            ? HttpResponse.json(
                { code: 'delegation_invalid', status: 403 },
                { status: 403, headers: { 'Content-Type': 'application/problem+json' } },
              )
            : HttpResponse.json(problem, { status: 404, headers: { 'Content-Type': 'application/problem+json' } }),
        ),
      )
      renderRouted(routes, {
        route: '/compose/p-9',
        actAs: OWNER,
        workspaces: [...workspaces, delegatedWorkspaceFixture(ENDED)],
      })

      expect(await screen.findByText('That post no longer exists.')).toBeInTheDocument()
      expect(getActAs()).toBe(OWNER)
      expect(screen.queryByText(/access to that workspace ended/i)).toBeNull()
    })

    it("offers the user's own workspace when the tab is in a delegated one", async () => {
      postOf(null)
      const user = userEvent.setup()
      renderRouted(routes, { route: '/compose/p-9', workspaces, actAs: OWNER })

      expect(await screen.findByText('That post is in your own workspace.')).toBeInTheDocument()
      await user.click(screen.getByRole('button', { name: 'Switch to my workspace' }))

      expect(await screen.findByDisplayValue('Hers')).toBeInTheDocument()
      expect(getActAs()).toBeNull()
    })

    it('says the post is gone when no workspace has it', async () => {
      postOf('00000000-0000-7000-8000-0000000000ff')
      renderRouted(routes, { route: '/compose/p-9', workspaces })

      expect(await screen.findByText('That post no longer exists.')).toBeInTheDocument()
      expect(screen.queryByRole('button', { name: /^Switch to/ })).toBeNull()
    })

    it('says the post is gone when there is only one workspace to look in', async () => {
      postOf(OWNER)
      renderRouted(routes, { route: '/compose/p-9', workspaces: [ownWorkspaceFixture()] })

      expect(await screen.findByText('That post no longer exists.')).toBeInTheDocument()
    })
  })

  describe('breadcrumb trail', () => {
    const shell = [{ element: <Shell />, children: pageRoutes }]
    const trail = () => screen.findByRole('navigation', { name: 'Breadcrumb' })

    it('says "New post" for a post not made yet', async () => {
      mockPostsServer()
      renderRouted(shell, { route: '/compose/new' })
      await textbox()
      const nav = await trail()
      expect(within(nav).getByRole('link', { name: 'Compose' })).toHaveAttribute('href', '/compose')
      expect(within(nav).getByText('New post')).toHaveAttribute('aria-current', 'page')
    })

    it('names a saved post by the first line of its text, with no request of its own', async () => {
      const s = mockPostsServer({ post: postFixture({ id: 'p1', text: 'Spring sale\nstarts today' }) })
      renderRouted(shell, { route: '/compose/p1' })
      await screen.findByDisplayValue(/Spring sale/)
      const nav = await trail()
      await waitFor(() => {
        expect(within(nav).getByText('Spring sale').parentElement).toHaveAttribute('aria-current', 'page')
      })
      expect(s.calls.gets).toBe(1)
    })

    it('asks before leaving when a crumb is clicked with unsaved text', async () => {
      mockPostsServer()
      server.use(http.get(`${API}/api/v1/me`, () => HttpResponse.json(meFixture())))
      const user = userEvent.setup()
      const { router } = renderRouted(shell, { route: '/compose/new' })
      // jsdom has no layout, so the shell's resize library swallows a pointer press; focus and type from the keyboard.
      const field = await textbox()
      act(() => {
        field.focus()
      })
      await user.keyboard('draft')
      expect(field).toHaveValue('draft')

      const link = within(await trail()).getByRole('link', { name: 'Compose' })
      act(() => {
        link.focus()
      })
      await user.keyboard('{Enter}')
      const dialog = await screen.findByRole('alertdialog')
      expect(within(dialog).getByText('Leave without saving?')).toBeInTheDocument()
      expect(here(router)).toBe('/compose/new')
    })
  })

  it('leaving an untouched composer does not ask', async () => {
    mockPostsServer()
    const { router } = renderRouted(routes, { route: '/compose/new' })
    await textbox()

    await act(() => router.navigate('/compose'))

    expect(here(router)).toBe('/compose')
    expect(screen.queryByRole('alertdialog')).toBeNull()
  })

  describe('an email target', () => {
    it('opening a post with an email target leaves the composer clean', async () => {
      // No document yet: the editor shows an empty email without writing one.
      mockEmailServer({ post: emailPost(null) })
      const { router } = renderRouted(routes, { route: '/compose/p1' })

      expect(await screen.findByRole('list', { name: 'Email blocks' })).toBeInTheDocument()
      expect(await screen.findByText('All changes saved.')).toBeInTheDocument()
      expect(screen.getByRole('button', { name: 'Save draft' })).toBeDisabled()

      await act(() => router.navigate('/compose'))
      expect(here(router)).toBe('/compose')
      expect(screen.queryByRole('alertdialog')).toBeNull()
    })

    it('direct agents without html_email keep the placeholder under the audience picker', async () => {
      mockEmailServer({ post: postFixture({ id: 'p1', targets: ['a4'] }) })
      renderRouted(routes, { route: '/compose/p1' })

      const picker = await screen.findByRole('region', { name: 'Audience' })
      const placeholder = await screen.findByText('This kind of account has no email editor in the web app yet.')
      expect(picker.compareDocumentPosition(placeholder) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
      expect(screen.queryByRole('list', { name: 'Email blocks' })).toBeNull()
    })
  })

  it('switching workspace with unsaved changes asks', async () => {
    mockPostsServer()
    const user = userEvent.setup()
    renderRouted(routes, {
      route: '/compose/new',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1')],
    })
    await user.type(await textbox(), 'unsaved')

    await user.click(await screen.findByRole('combobox', { name: 'Workspace' }))
    await user.click(await screen.findByRole('option', { name: /Olive Owner/ }))
    const dialog = await screen.findByRole('alertdialog')
    expect(within(dialog).getByText('Switch workspace?')).toBeInTheDocument()
    expect(getActAs()).toBeNull()
    await user.click(within(dialog).getByRole('button', { name: 'Cancel' }))
    expect(getActAs()).toBeNull()

    await user.click(screen.getByRole('combobox', { name: 'Workspace' }))
    await user.click(await screen.findByRole('option', { name: /Olive Owner/ }))
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Switch anyway' }))
    await waitFor(() => {
      expect(getActAs()).toBe('owner-1')
    })
    // Thrown away on purpose: nothing is kept for later.
    expect(sessionStorage.getItem(UNSAVED_DRAFT_KEY)).toBeNull()
  })

  it('a forced switch keeps the unsaved text for the next visit', async () => {
    mockPostsServer()
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/new' })
    await user.type(await textbox(), 'precious words')

    // The server ends the grant under the tab: nobody can be asked. The workspace falls back to the own
    // one, the composer opens afresh there, and offers what was kept.
    act(() => {
      setActAs('owner-9')
    })

    expect(await screen.findByText('Your unsaved changes')).toBeInTheDocument()
    expect(screen.getByText('precious words')).toBeInTheDocument()
    expect(sessionStorage.getItem(UNSAVED_DRAFT_KEY)).toBeNull() // offered once
    await user.click(screen.getByRole('button', { name: 'Reapply my changes' }))
    expect(screen.getByLabelText('What do you want to say?')).toHaveValue('precious words')
  })

  it('a locked post explains and links to the queue', async () => {
    const s = mockPostsServer({ post: postFixture({ id: 'p1', text: 'v1' }) })
    s.faults.patch.push({ status: 409, code: 'post_locked' })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/p1' })

    await user.type(await textbox(), '!')
    await user.click(screen.getByRole('button', { name: 'Save draft' }))

    expect(
      await screen.findByText(/This post is still publishing\. Finish or cancel that run first\./),
    ).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Open the queue' })).toHaveAttribute('href', '/queue?post=p1')
  })

  it('a conflict shows the unsaved changes panel and reapplies them', async () => {
    const s = mockPostsServer({ post: postFixture({ id: 'p1', text: 'v1' }) })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/p1' })
    const field = await textbox()
    await user.clear(field)
    await user.type(field, 'mine')
    s.externalEdit({ text: 'theirs' })

    await user.click(screen.getByRole('button', { name: 'Save draft' }))

    expect(await screen.findByText('Your unsaved changes')).toBeInTheDocument()
    expect(screen.getByText('mine')).toBeInTheDocument()
    expect(screen.getByLabelText('What do you want to say?')).toHaveValue('theirs')
    await user.click(screen.getByRole('button', { name: 'Reapply my changes' }))
    expect(screen.getByLabelText('What do you want to say?')).toHaveValue('mine')
    await user.click(screen.getByRole('button', { name: 'Save draft' }))
    await waitFor(() => {
      expect(s.calls.patches).toHaveLength(2)
    })
    expect(s.calls.patches[1]).toMatchObject({ body: { text: 'mine' } })
  })

  it('delete needs publish after live history even when the post is a draft again', async () => {
    mockPostsServer({ post: postFixture({ id: 'p1', status: 'draft', has_live_history: true }) })
    const edit = renderRouted(routes, {
      route: '/compose/p1',
      actAs: 'owner-1',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'edit' })],
    })
    await textbox()
    expect(screen.queryByRole('button', { name: 'Delete' })).toBeNull()
    edit.unmount()

    mockPostsServer({ post: postFixture({ id: 'p1', status: 'draft', has_live_history: true }) })
    renderRouted(routes, {
      route: '/compose/p1',
      actAs: 'owner-1',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'publish' })],
    })
    expect(await screen.findByRole('button', { name: 'Delete' })).toBeInTheDocument()
  })

  it('a post with no live history can be deleted at edit level, after asking', async () => {
    const s = mockPostsServer({ post: postFixture({ id: 'p1', has_live_history: false }) })
    const user = userEvent.setup()
    const { router } = renderRouted(routes, {
      route: '/compose/p1',
      actAs: 'owner-1',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'edit' })],
    })

    await user.click(await screen.findByRole('button', { name: 'Delete' }))
    expect(s.calls.deletes).toHaveLength(0)
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Delete' }))

    await waitFor(() => {
      expect(s.calls.deletes).toHaveLength(1)
    })
    expect(s.calls.deletes[0]?.ifMatch).toBe('"v1-t1"')
    await waitFor(() => {
      expect(here(router)).toBe('/compose')
    })
  })

  it('a view-level grant reads the post and cannot change it', async () => {
    mockPostsServer({ post: postFixture({ id: 'p1', text: 'read me', tags: ['x'] }) })
    renderRouted(routes, {
      route: '/compose/p1',
      actAs: 'owner-1',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'view' })],
    })

    const field = await textbox()
    expect(field).toHaveValue('read me')
    expect(field).toHaveAttribute('readonly')
    expect(screen.queryByRole('button', { name: 'Save draft' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Add files' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Delete' })).toBeNull()
    expect(screen.getByText(/Changing it needs the edit level/)).toBeInTheDocument()
  })

  it('says when a post does not exist', async () => {
    mockPostsServer()
    renderRouted(routes, { route: '/compose/missing' })

    expect(await screen.findByText('That post no longer exists.')).toBeInTheDocument()
  })

  describe.each(['ltr', 'rtl'] as const)('in %s', (dir) => {
    beforeEach(() => {
      document.documentElement.dir = dir
    })
    afterEach(() => {
      document.documentElement.dir = 'ltr'
    })

    it('keeps what a person writes in its own direction and uses logical classes', async () => {
      mockPostsServer({ post: postFixture({ id: 'p1', text: 'שלום', link: 'https://a.example/', tags: ['ת'] }) })
      const { container } = renderRouted(routes, { route: '/compose/p1' })

      expect(await textbox()).toHaveAttribute('dir', 'auto')
      expect(screen.getByLabelText('Link (optional)')).toHaveAttribute('dir', 'auto')
      expect(screen.getByRole('textbox', { name: 'Tags' })).toHaveAttribute('dir', 'auto')
      expect(screen.getByText('#ת')).toHaveAttribute('dir', 'auto')
      expect(container.innerHTML).not.toMatch(/(^|\s)(left|right|ml|mr|pl|pr)-/)
    })
  })
})
