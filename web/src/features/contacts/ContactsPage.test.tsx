import { act, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { API, delegatedWorkspaceFixture, ownWorkspaceFixture } from '@/test/fixtures'
import { createTestClock } from '@/test/clock'
import { renderRouted } from '@/test/render'
import { server } from '@/test/server'
import { keepsOnSwitch } from '@/workspace/paths'
import { ContactPage } from './ContactPage'
import { ContactsPage } from './ContactsPage'
import { contactFixture, listFixture, mockContacts, problem } from './contactsServer'

const routes = [
  { path: '/contacts', element: <ContactsPage /> },
  { path: '/contacts/:id', element: <ContactPage /> },
]

const delegate = (level: 'view' | 'edit') => ({
  actAs: 'owner-1',
  workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level })],
})

describe('ContactsPage', () => {
  it('contacts list filters live in the URL and are sent as list_id, tag, status', async () => {
    const calls = mockContacts({ contacts: [contactFixture()], lists: [listFixture()] })
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/contacts?list=l1&tag=vip&status=bounced&page=2&size=50' })

    await screen.findByText('ada@example.com')
    const sent = calls.contactQueries[0]
    expect(sent.get('list_id')).toBe('l1')
    expect(sent.get('tag')).toBe('vip')
    expect(sent.get('status')).toBe('bounced')
    expect(sent.get('page')).toBe('2')
    expect(sent.get('page_size')).toBe('50')
    expect(sent.has('q')).toBe(false)

    // Changing a filter writes it to the URL and goes back to page 1.
    await user.click(screen.getByRole('combobox', { name: 'Status' }))
    await user.click(await screen.findByRole('option', { name: 'Subscribed' }))
    await waitFor(() => {
      expect(router.state.location.search).toContain('status=subscribed')
    })
    expect(router.state.location.search).not.toContain('page=')
    await waitFor(() => {
      expect(calls.contactQueries.at(-1)?.get('status')).toBe('subscribed')
    })
  })

  it('the list filter offers every list, past the first page of 100', async () => {
    mockContacts({ contacts: [contactFixture()] })
    const all = Array.from({ length: 101 }, (_, i) =>
      listFixture({ id: `l${String(i + 1)}`, name: `List ${String(i + 1)}` }),
    )
    server.use(
      http.get(`${API}/api/v1/contact-lists`, ({ request }) => {
        const query = new URL(request.url).searchParams
        const size = Number(query.get('page_size'))
        const start = (Number(query.get('page')) - 1) * size
        return HttpResponse.json({ data: all.slice(start, start + size), total: all.length })
      }),
    )
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts' })

    await screen.findByText('ada@example.com')
    await user.click(screen.getByRole('combobox', { name: 'List' }))
    expect(await screen.findByRole('option', { name: 'List 101' })).toBeInTheDocument()
  })

  it('search is sent as q after typing stops and resets the page', async () => {
    const clock = createTestClock(Date.parse('2030-01-01T00:00:00Z'))
    const calls = mockContacts({ contacts: [contactFixture()] })
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/contacts?page=3', clock })

    await screen.findByText('ada@example.com')
    expect(calls.contactQueries[0].get('page')).toBe('3')
    const box = screen.getByRole('searchbox', { name: 'Search by email or name' })
    expect(box).toHaveAttribute('maxlength', '100')
    await user.type(box, ' ada ')

    // Nothing is sent while the user is still typing.
    expect(calls.contactQueries.some((q) => q.has('q'))).toBe(false)
    await waitFor(() => {
      expect(clock.pending()).toBeGreaterThan(0)
    })
    act(() => {
      clock.advance(299)
    })
    expect(calls.contactQueries.some((q) => q.has('q'))).toBe(false)
    act(() => {
      clock.advance(1)
    })
    await waitFor(() => {
      expect(calls.contactQueries.at(-1)?.get('q')).toBe('ada')
    })
    expect(calls.contactQueries.at(-1)?.get('page')).toBe('1')
    expect(router.state.location.search).toBe('?q=ada')
  })

  it('the search box follows Back and Forward instead of writing its old text back', async () => {
    const clock = createTestClock(Date.parse('2030-01-01T00:00:00Z'))
    const calls = mockContacts({ contacts: [contactFixture()] })
    const { router } = renderRouted(routes, { route: '/contacts?q=ada', clock })

    await screen.findByText('ada@example.com')
    const box = screen.getByRole('searchbox', { name: 'Search by email or name' })
    expect(box).toHaveValue('ada')

    await act(() => router.navigate('/contacts'))
    await waitFor(() => {
      expect(box).toHaveValue('')
    })
    await waitFor(() => {
      expect(calls.contactQueries.at(-1)?.has('q')).toBe(false)
    })
    // No timer is left to put the old text back into the URL.
    expect(clock.pending()).toBe(0)
    act(() => {
      clock.advance(300)
    })
    expect(router.state.location.search).toBe('')

    await act(() => router.navigate(-1))
    await waitFor(() => {
      expect(box).toHaveValue('ada')
    })
    expect(clock.pending()).toBe(0)
    expect(router.state.location.search).toBe('?q=ada')
  })

  it('/contacts stays on a workspace switch', () => {
    expect(keepsOnSwitch('/contacts')).toBe(true)
    expect(keepsOnSwitch('/contacts/lists')).toBe(true)
    expect(keepsOnSwitch('/contacts/suppressions')).toBe(true)
    expect(keepsOnSwitch('/contacts/c1')).toBe(false)
  })

  it('shows every status with its label', async () => {
    mockContacts({
      contacts: [
        contactFixture({ id: 'a', email: 'a@example.com', status: 'subscribed' }),
        contactFixture({ id: 'b', email: 'b@example.com', status: 'unsubscribed' }),
        contactFixture({ id: 'c', email: 'c@example.com', status: 'bounced' }),
        contactFixture({ id: 'd', email: 'd@example.com', status: 'complained' }),
      ],
    })
    renderRouted(routes, { route: '/contacts' })

    const table = await screen.findByRole('table', { name: 'Contacts' })
    for (const label of ['Subscribed', 'Unsubscribed', 'Bounced', 'Reported as spam']) {
      expect(within(table).getByText(label)).toBeInTheDocument()
    }
  })

  it('create needs consent source', async () => {
    const calls = mockContacts()
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts' })

    await user.click(await screen.findByRole('button', { name: 'Add contact' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Email'), 'new@example.com')
    const save = within(dialog).getByRole('button', { name: 'Save' })
    expect(save).toBeDisabled()

    await user.type(within(dialog).getByLabelText('Where they agreed to hear from you'), 'signup form')
    expect(save).toBeEnabled()
    await user.type(within(dialog).getByLabelText('First name'), 'Nia')
    await user.type(within(dialog).getByLabelText('Tags'), 'vip{Enter}')
    await user.click(within(dialog).getByRole('button', { name: 'Add a field' }))
    await user.type(within(dialog).getByLabelText('Field name'), 'plan')
    await user.type(within(dialog).getByLabelText('Field value'), 'pro')
    await user.click(save)

    await waitFor(() => {
      expect(calls.posts).toEqual([
        {
          email: 'new@example.com',
          first_name: 'Nia',
          tags: ['vip'],
          fields: { plan: 'pro' },
          consent_source: 'signup form',
        },
      ])
    })
  })

  it('names and field values stop at the merge value maximum', async () => {
    mockContacts()
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts' })

    await user.click(await screen.findByRole('button', { name: 'Add contact' }))
    const dialog = await screen.findByRole('dialog')
    await user.click(within(dialog).getByRole('button', { name: 'Add a field' }))
    for (const label of ['First name', 'Last name', 'Field value']) {
      expect(within(dialog).getByLabelText(label)).toHaveAttribute('maxlength', '256')
    }
  })

  it('create says an existing address is updated, and opens the returned contact', async () => {
    mockContacts({ contacts: [contactFixture({ id: 'new', email: 'ada@example.com' })] })
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/contacts' })

    await user.click(await screen.findByRole('button', { name: 'Add contact' }))
    const dialog = await screen.findByRole('dialog')
    expect(
      within(dialog).getByText('If this address is already a contact, its details are updated'),
    ).toBeInTheDocument()
    await user.type(within(dialog).getByLabelText('Email'), 'ada@example.com')
    await user.type(within(dialog).getByLabelText('Where they agreed to hear from you'), 'form')
    await user.click(within(dialog).getByRole('button', { name: 'Save' }))

    await waitFor(() => {
      expect(router.state.location.pathname).toBe('/contacts/new')
    })
  })

  it('contact_limit_exceeded (409) shows the cap', async () => {
    mockContacts()
    server.use(http.post(`${API}/api/v1/contacts`, () => problem(409, 'contact_limit_exceeded', { limit: 2500 })))
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts' })

    await user.click(await screen.findByRole('button', { name: 'Add contact' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Email'), 'new@example.com')
    await user.type(within(dialog).getByLabelText('Where they agreed to hear from you'), 'form')
    await user.click(within(dialog).getByRole('button', { name: 'Save' }))

    expect(await within(dialog).findByText(/You have reached your contacts limit of 2,500\./)).toBeInTheDocument()
  })

  it('contact_limit_exceeded without a cap still explains', async () => {
    mockContacts()
    server.use(http.post(`${API}/api/v1/contacts`, () => problem(409, 'contact_limit_exceeded')))
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts' })

    await user.click(await screen.findByRole('button', { name: 'Add contact' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Email'), 'new@example.com')
    await user.type(within(dialog).getByLabelText('Where they agreed to hear from you'), 'form')
    await user.click(within(dialog).getByRole('button', { name: 'Save' }))

    expect(await within(dialog).findByText(/You have reached your contacts limit\. /)).toBeInTheDocument()
  })

  it('email is read-only when editing', async () => {
    mockContacts({ contacts: [contactFixture()] })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts/c1' })

    await user.click(await screen.findByRole('button', { name: 'Edit' }))
    const dialog = await screen.findByRole('dialog')
    expect(within(dialog).getByLabelText('Email')).toHaveAttribute('readonly')
    expect(within(dialog).getByLabelText('Email')).toHaveValue('ada@example.com')
    expect(within(dialog).queryByText(/already a contact/)).toBeNull()
  })

  it('an edit sends only what changed', async () => {
    const calls = mockContacts({ contacts: [contactFixture()] })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts/c1' })

    await user.click(await screen.findByRole('button', { name: 'Edit' }))
    const dialog = await screen.findByRole('dialog')
    await user.clear(within(dialog).getByLabelText('Last name'))
    await user.type(within(dialog).getByLabelText('Last name'), 'King')
    await user.click(within(dialog).getByRole('button', { name: 'Save' }))

    await waitFor(() => {
      expect(calls.patches).toEqual([{ id: 'c1', body: { last_name: 'King' } }])
    })
  })

  it('a contact with no consent source can be edited, and the empty source is not sent', async () => {
    const calls = mockContacts({ contacts: [contactFixture({ consent_source: null })] })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts/c1' })

    await user.click(await screen.findByRole('button', { name: 'Edit' }))
    const dialog = await screen.findByRole('dialog')
    expect(within(dialog).getByLabelText('Where they agreed to hear from you')).toHaveValue('')
    await user.clear(within(dialog).getByLabelText('Last name'))
    await user.type(within(dialog).getByLabelText('Last name'), 'King')
    const save = within(dialog).getByRole('button', { name: 'Save' })
    expect(save).toBeEnabled()
    await user.click(save)

    await waitFor(() => {
      expect(calls.patches).toEqual([{ id: 'c1', body: { last_name: 'King' } }])
    })
  })

  it('setting unsubscribed explains', async () => {
    const calls = mockContacts({ contacts: [contactFixture()] })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts/c1' })

    await user.click(await screen.findByRole('button', { name: 'Edit' }))
    const dialog = await screen.findByRole('dialog')
    expect(within(dialog).queryByText(/will not email this address again/)).toBeNull()
    await user.click(within(dialog).getByRole('combobox', { name: 'Status' }))
    await user.click(await screen.findByRole('option', { name: 'Unsubscribed' }))
    expect(
      within(dialog).getByText('postit will not email this address again until you set it back to subscribed'),
    ).toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Save' }))

    await waitFor(() => {
      expect(calls.patches).toEqual([{ id: 'c1', body: { status: 'unsubscribed' } }])
    })
  })

  it('status_not_settable and suppressed show their messages', async () => {
    mockContacts({ contacts: [contactFixture({ status: 'unsubscribed' })] })
    server.use(http.patch(`${API}/api/v1/contacts/:id`, () => problem(409, 'suppressed')))
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts/c1' })

    await user.click(await screen.findByRole('button', { name: 'Edit' }))
    const dialog = await screen.findByRole('dialog')
    await user.click(within(dialog).getByRole('combobox', { name: 'Status' }))
    await user.click(await screen.findByRole('option', { name: 'Subscribed' }))
    await user.click(within(dialog).getByRole('button', { name: 'Save' }))
    expect(await within(dialog).findByText(/on your do-not-email list/)).toBeInTheDocument()

    server.use(http.patch(`${API}/api/v1/contacts/:id`, () => problem(409, 'status_not_settable')))
    await user.click(within(dialog).getByRole('button', { name: 'Save' }))
    expect(await within(dialog).findByText("That status can't be set by hand.")).toBeInTheDocument()
  })

  it('a delegate subscribing an owner-unsubscribed contact sees owner_only', async () => {
    mockContacts({ contacts: [contactFixture({ status: 'unsubscribed' })] })
    server.use(http.patch(`${API}/api/v1/contacts/:id`, () => problem(403, 'owner_only')))
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts/c1', ...delegate('edit') })

    await user.click(await screen.findByRole('button', { name: 'Edit' }))
    const dialog = await screen.findByRole('dialog')
    await user.click(within(dialog).getByRole('combobox', { name: 'Status' }))
    await user.click(await screen.findByRole('option', { name: 'Subscribed' }))
    await user.click(within(dialog).getByRole('button', { name: 'Save' }))

    expect(
      await within(dialog).findByText('Only the owner can subscribe a contact the owner unsubscribed.'),
    ).toBeInTheDocument()
  })

  it('a bounced contact has no status control', async () => {
    mockContacts({ contacts: [contactFixture({ status: 'bounced' })] })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts/c1' })

    await user.click(await screen.findByRole('button', { name: 'Edit' }))
    const dialog = await screen.findByRole('dialog')
    expect(within(dialog).queryByRole('combobox', { name: 'Status' })).toBeNull()
    expect(within(dialog).getByText(/can't be changed by hand/)).toBeInTheDocument()
  })

  it('contact page shows the lists it is in', async () => {
    mockContacts({
      contacts: [contactFixture()],
      lists: [listFixture(), listFixture({ id: 'l2', name: 'Customers' })],
      members: { l1: ['c1'] },
    })
    renderRouted(routes, { route: '/contacts/c1' })

    expect(await screen.findByText('Newsletter')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Remove from Customers' })).toBeNull()
    expect(screen.getByRole('button', { name: 'Remove from Newsletter' })).toBeInTheDocument()
  })

  it('list membership add and remove', async () => {
    const calls = mockContacts({
      contacts: [contactFixture()],
      lists: [listFixture(), listFixture({ id: 'l2', name: 'Customers' })],
      members: { l1: ['c1'] },
    })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/contacts/c1' })

    await user.click(await screen.findByRole('combobox', { name: 'Add to a list' }))
    expect(screen.queryByRole('option', { name: 'Newsletter' })).toBeNull()
    await user.click(await screen.findByRole('option', { name: 'Customers' }))
    await user.click(screen.getByRole('button', { name: 'Add' }))
    await waitFor(() => {
      expect(calls.added).toEqual(['l2:c1'])
    })
    expect(await screen.findByRole('button', { name: 'Remove from Customers' })).toBeInTheDocument()

    await user.click(screen.getByRole('button', { name: 'Remove from Newsletter' }))
    await waitFor(() => {
      expect(calls.removed).toEqual(['l1:c1'])
    })
    await waitFor(() => {
      expect(screen.queryByRole('button', { name: 'Remove from Newsletter' })).toBeNull()
    })
  })

  it('deleting a contact asks first', async () => {
    const calls = mockContacts({ contacts: [contactFixture()] })
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/contacts/c1' })

    await user.click(await screen.findByRole('button', { name: 'Delete contact' }))
    const confirm = await screen.findByRole('alertdialog')
    expect(calls.deletedContacts).toEqual([])
    await user.click(within(confirm).getByRole('button', { name: 'Delete contact' }))
    await waitFor(() => {
      expect(calls.deletedContacts).toEqual(['c1'])
    })
    await waitFor(() => {
      expect(router.state.location.pathname).toBe('/contacts')
    })
  })

  it('a deleted contact is not read again before the page leaves', async () => {
    const calls = mockContacts({ contacts: [contactFixture()] })
    let reads = 0
    let gone = false
    server.use(
      http.get(`${API}/api/v1/contacts/c1`, () => {
        reads += 1
        return gone ? problem(404, 'not_found') : HttpResponse.json(contactFixture())
      }),
      http.delete(`${API}/api/v1/contacts/c1`, () => {
        gone = true
        return new HttpResponse(null, { status: 204 })
      }),
    )
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/contacts/c1' })

    await user.click(await screen.findByRole('button', { name: 'Delete contact' }))
    const before = reads
    const listed = calls.contactQueries.length
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Delete contact' }))
    await waitFor(() => {
      expect(router.state.location.pathname).toBe('/contacts')
    })
    // The list page has asked for its contacts, so anything the delete set off has been sent by now.
    await waitFor(() => {
      expect(calls.contactQueries.length).toBeGreaterThan(listed)
    })
    expect(reads).toBe(before)
  })

  it('view level is read-only', async () => {
    mockContacts({ contacts: [contactFixture()], lists: [listFixture()], members: { l1: ['c1'] } })
    renderRouted(routes, { route: '/contacts', ...delegate('view') })

    expect(await screen.findByText('ada@example.com')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Add contact' })).toBeNull()

    await userEvent.setup().click(screen.getByRole('link', { name: 'ada@example.com' }))
    expect(await screen.findByText('Newsletter')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Edit' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Delete contact' })).toBeNull()
    expect(screen.queryByRole('button', { name: /^Remove from / })).toBeNull()
    expect(screen.queryByRole('combobox', { name: 'Add to a list' })).toBeNull()
  })

  it('delegate sees no import or export', async () => {
    mockContacts({ contacts: [contactFixture()] })
    renderRouted(routes, { route: '/contacts', ...delegate('edit') })
    expect(await screen.findByRole('button', { name: 'Add contact' })).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Export CSV' })).toBeNull()
    expect(screen.queryByRole('link', { name: 'Import' })).toBeNull()
  })

  it('the owner sees import and export', async () => {
    mockContacts({ contacts: [contactFixture()] })
    renderRouted(routes, { route: '/contacts' })
    expect(await screen.findByRole('button', { name: 'Export CSV' })).toBeInTheDocument()
    expect(screen.getAllByRole('link', { name: 'Import' }).length).toBeGreaterThan(0)
  })

  it('rtl render', async () => {
    mockContacts({
      contacts: [contactFixture({ email: 'منى@example.com', first_name: 'منى', last_name: 'علي', tags: ['عميل'] })],
    })
    renderRouted(routes, { route: '/contacts' })

    expect(await screen.findByText('منى@example.com')).toHaveAttribute('dir', 'auto')
    expect(screen.getByText('منى علي')).toHaveAttribute('dir', 'auto')
    expect(screen.getByText('عميل')).toHaveAttribute('dir', 'auto')
  })
})
