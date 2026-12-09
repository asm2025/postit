import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { delegatedWorkspaceFixture, ownWorkspaceFixture } from '@/test/fixtures'
import { renderRouted } from '@/test/render'
import { ContactsPage } from './ContactsPage'
import { ListsPage } from './ListsPage'
import { contactFixture, listFixture, mockContacts } from './contactsServer'

const routes = [
  { path: '/contacts', element: <ContactsPage /> },
  { path: '/contacts/lists', element: <ListsPage /> },
]

describe('ListsPage', () => {
  it('creates and renames a list', async () => {
    const calls = mockContacts({ lists: [listFixture()] })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts/lists' })

    await user.click(await screen.findByRole('button', { name: 'New list' }))
    await user.type(screen.getByLabelText('Name'), 'Customers')
    await user.click(screen.getByRole('button', { name: 'Save' }))
    await waitFor(() => {
      expect(calls.createdLists).toEqual([{ name: 'Customers' }])
    })

    await user.click(await screen.findByRole('button', { name: 'Rename Newsletter' }))
    const input = screen.getByLabelText('Name')
    expect(input).toHaveValue('Newsletter')
    await user.clear(input)
    await user.type(input, 'Weekly')
    await user.click(screen.getByRole('button', { name: 'Save' }))
    await waitFor(() => {
      expect(calls.renamedLists).toEqual([{ id: 'l1', body: { name: 'Weekly' } }])
    })
  })

  it('shows the member count and a row opens the contacts filtered by the list', async () => {
    mockContacts({ lists: [listFixture({ members: 3 })], contacts: [contactFixture()] })
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/contacts/lists' })

    const table = await screen.findByRole('table', { name: 'Contact lists' })
    expect(within(table).getByText('3')).toBeInTheDocument()
    await user.click(screen.getByRole('link', { name: 'Show the members of Newsletter' }))

    await waitFor(() => {
      expect(router.state.location.pathname).toBe('/contacts')
    })
    expect(router.state.location.search).toBe('?list=l1')
    expect(await screen.findByRole('heading', { name: 'Members of Newsletter' })).toBeInTheDocument()
  })

  it('delete list explains contacts stay', async () => {
    const calls = mockContacts({ lists: [listFixture()] })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts/lists' })

    await user.click(await screen.findByRole('button', { name: 'Delete Newsletter' }))
    const dialog = await screen.findByRole('alertdialog')
    expect(within(dialog).getByText(/Contacts stay; they just leave the list\./)).toBeInTheDocument()
    expect(calls.deletedLists).toEqual([])
    await user.click(within(dialog).getByRole('button', { name: 'Delete' }))
    await waitFor(() => {
      expect(calls.deletedLists).toEqual(['l1'])
    })
  })

  it('view level is read-only', async () => {
    mockContacts({ lists: [listFixture()] })
    renderRouted(routes, {
      route: '/contacts/lists',
      actAs: 'owner-1',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'view' })],
    })

    expect(await screen.findByText('Newsletter')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'New list' })).toBeNull()
    expect(screen.queryByRole('button', { name: /^Rename / })).toBeNull()
    expect(screen.queryByRole('button', { name: /^Delete / })).toBeNull()
  })

  it('shows a list name in its own direction', async () => {
    mockContacts({ lists: [listFixture({ name: 'النشرة' })] })
    renderRouted(routes, { route: '/contacts/lists' })

    expect(await screen.findByText('النشرة')).toHaveAttribute('dir', 'auto')
  })
})
