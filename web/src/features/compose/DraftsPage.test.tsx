import { screen, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { delegatedWorkspaceFixture, ownWorkspaceFixture, postFixture } from '@/test/fixtures'
import { mockPostsServer } from '@/test/postsServer'
import { renderRouted } from '@/test/render'
import { ComposerRoute } from './ComposerPage'
import { DraftsPage } from './DraftsPage'

const routes = [
  { path: '/compose', element: <DraftsPage /> },
  { path: '/compose/:postId', element: <ComposerRoute /> },
]

describe('DraftsPage', () => {
  it('lists drafts by default, each by its first line', async () => {
    const s = mockPostsServer({ post: postFixture({ id: 'p1', text: 'First line\nsecond line' }) })
    renderRouted(routes, { route: '/compose' })

    const link = await screen.findByRole('link', { name: 'First line' })
    expect(link).toHaveAttribute('href', '/compose/p1')
    expect(within(link).getByText('First line')).toHaveAttribute('dir', 'auto')
    expect(s.calls.lists[0]).toContain('status=draft')
  })

  it('asks for posts only, not comments', async () => {
    const s = mockPostsServer({ post: postFixture() })
    renderRouted(routes, { route: '/compose' })
    await screen.findByRole('link', { name: 'Hello' })

    expect(s.calls.lists[0]).toContain('kind=post')
  })

  it('shows "No text" for a media-only post and filters by status', async () => {
    const s = mockPostsServer({ post: postFixture({ id: 'p1', text: '' }) })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose' })
    expect(await screen.findByRole('link', { name: 'No text' })).toBeInTheDocument()

    await user.click(screen.getByRole('combobox', { name: 'Show posts that are' }))
    await user.click(await screen.findByRole('option', { name: 'Published' }))

    await screen.findByRole('combobox', { name: 'Show posts that are' })
    expect(s.calls.lists.at(-1)).toContain('status=published')
  })

  it('an edit-level user sees New post, a view-level user does not', async () => {
    mockPostsServer()
    const own = renderRouted(routes, { route: '/compose' })
    expect(await screen.findByRole('link', { name: 'New post' })).toBeInTheDocument()
    own.unmount()

    mockPostsServer()
    renderRouted(routes, {
      route: '/compose',
      actAs: 'owner-1',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'view' })],
    })
    expect(await screen.findByText('No posts here yet.')).toBeInTheDocument()
    expect(screen.queryByRole('link', { name: 'New post' })).toBeNull()
  })

  it('New post opens /compose/new', async () => {
    mockPostsServer()
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/compose' })

    await user.click(await screen.findByRole('link', { name: 'New post' }))

    expect(router.state.location.pathname).toBe('/compose/new')
    expect(await screen.findByLabelText('What do you want to say?')).toBeInTheDocument()
  })
})
