import { act, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { Outlet } from 'react-router'
import { useWorkspace } from '@/workspace/context'
import {
  accountFixture,
  delegatedWorkspaceFixture,
  ownWorkspaceFixture,
  platformFixture,
  postFixture,
} from '@/test/fixtures'
import { mockPostsServer } from '@/test/postsServer'
import { renderRouted } from '@/test/render'
import { setActAs } from '@/workspace/store'
import { WorkspaceSwitcher } from '@/workspace/WorkspaceSwitcher'
import { ComposerRoute } from './ComposerPage'
import { UNSAVED_DRAFT_KEY } from './ComposerProvider'

/** What the shell does: the routed page starts afresh whenever the workspace changes. */
function Page() {
  const { workspaceKey } = useWorkspace()
  return (
    <>
      <WorkspaceSwitcher />
      <Outlet key={workspaceKey} />
    </>
  )
}

const routes = [
  {
    element: <Page />,
    children: [
      { path: '/', element: <p>home</p> },
      { path: '/compose/:postId', element: <ComposerRoute /> },
    ],
  },
]
const OWNER = 'owner-1'
const delegated = {
  actAs: OWNER,
  workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER)],
}
const textbox = () => screen.findByLabelText('What do you want to say?')

beforeEach(() => {
  sessionStorage.clear()
})

describe('leaving a workspace from the composer', () => {
  it('a forced switch out of a delegated workspace keeps the draft for the next visit to that workspace', async () => {
    mockPostsServer()
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/new', ...delegated })
    await user.type(await textbox(), 'kept for the owner workspace')

    act(() => {
      setActAs(null) // the server ended the grant: back to the own workspace
    })

    // The own workspace is a different place: nothing is offered there, and nothing is thrown away.
    await waitFor(() => {
      expect(screen.queryByText('Your unsaved changes')).toBeNull()
    })
    expect(JSON.parse(sessionStorage.getItem(UNSAVED_DRAFT_KEY) ?? '{}')).toMatchObject({
      owner: OWNER,
      base: { text: 'kept for the owner workspace' },
    })

    act(() => {
      setActAs(OWNER)
    })

    expect(await screen.findByText('Your unsaved changes')).toBeInTheDocument()
    expect(screen.getByText('kept for the owner workspace')).toBeInTheDocument()
    expect(sessionStorage.getItem(UNSAVED_DRAFT_KEY)).toBeNull() // offered once
  })

  it('a kept draft is offered only in the post it was written in', async () => {
    mockPostsServer({ post: postFixture({ id: 'p2', text: 'other post' }) })
    const kept = { owner: OWNER, postId: 'p1', base: { text: 'for p1', link: null, tags: [] } }
    sessionStorage.setItem(UNSAVED_DRAFT_KEY, JSON.stringify(kept))
    renderRouted(routes, { route: '/compose/p2', ...delegated })

    expect(await textbox()).toHaveValue('other post')
    expect(screen.queryByText('Your unsaved changes')).toBeNull()
    expect(JSON.parse(sessionStorage.getItem(UNSAVED_DRAFT_KEY) ?? '{}')).toMatchObject(kept)
  })

  it('switching workspace from a dirty post goes home instead of staying on that post', async () => {
    mockPostsServer({ post: postFixture({ id: 'p1', text: 'v1' }) })
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/compose/p1', ...delegated })
    await user.type(await textbox(), '!')

    await user.click(screen.getByRole('combobox', { name: 'Workspace' }))
    await user.click(await screen.findByRole('option', { name: 'My workspace' }))
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Switch anyway' }))

    await waitFor(() => {
      expect(router.state.location.pathname).toBe('/')
    })
    expect(await screen.findByText('home')).toBeInTheDocument()
    expect(screen.queryByRole('alertdialog')).toBeNull()
  })
})

describe('saving a new post that does not all go through', () => {
  it('moves to the created post even when an override fails after it', async () => {
    const s = mockPostsServer({
      accounts: [accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' })],
      platforms: [platformFixture('p1', 'Chirper')],
    })
    s.faults.put.push({ status: 500, code: 'internal' })
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/compose/new' })
    await user.type(await textbox(), 'hello')
    await user.click(await screen.findByRole('checkbox', { name: 'Shop' }))
    await user.click(await screen.findByRole('radio', { name: 'Change it for this account' }))

    await user.click(screen.getByRole('button', { name: 'Save draft' }))

    // The post exists: the address says so, and what failed stays unsaved.
    await waitFor(() => {
      expect(router.state.location.pathname).toBe('/compose/p-new')
    })
    expect(await screen.findByText('You have changes that are not saved.')).toBeInTheDocument()
    expect(s.calls.creates).toHaveLength(1)
    await user.click(screen.getByRole('button', { name: 'Save draft' }))
    await waitFor(() => {
      expect(s.calls.puts).toHaveLength(2)
    })
    expect(s.calls.creates).toHaveLength(1) // saved again, not created again
  })
})

describe('Save and publish', () => {
  it('does not open the dialog when more was typed while the save ran', async () => {
    const s = mockPostsServer({
      post: postFixture({ id: 'p1', text: 'v1', targets: ['a1'] }),
      accounts: [accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' })],
      platforms: [platformFixture('p1', 'Chirper')],
    })
    s.delays.patch = 300
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/p1' })
    const field = await textbox()
    await user.type(field, '!')

    await user.click(await screen.findByRole('button', { name: 'Save and publish' }))
    await user.type(field, '?') // while the save is still running

    await waitFor(() => {
      expect(s.calls.patches).toHaveLength(1)
    })
    await new Promise((resolve) => setTimeout(resolve, 500))
    expect(screen.queryByRole('dialog', { name: 'Publish this post' })).toBeNull()
    expect(screen.getByText('You have changes that are not saved.')).toBeInTheDocument()
  })
})
