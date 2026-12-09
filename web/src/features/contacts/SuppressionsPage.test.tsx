import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http } from 'msw'
import contacts from '@/i18n/en-US/contacts.json'
import { API, delegatedWorkspaceFixture, ownWorkspaceFixture } from '@/test/fixtures'
import { renderRouted } from '@/test/render'
import { server } from '@/test/server'
import { CONTACT_STATUSES, SUPPRESSION_REASONS } from './queries'
import { mockContacts, problem, suppressionFixture } from './contactsServer'
import { SuppressionsPage } from './SuppressionsPage'

const routes = [{ path: '/contacts/suppressions', element: <SuppressionsPage /> }]
const route = '/contacts/suppressions'

describe('SuppressionsPage', () => {
  it('only bounced suppressions offer remove, and only to the owner', async () => {
    const calls = mockContacts({
      suppressions: [
        suppressionFixture(),
        suppressionFixture({ id: 's2', reason: 'unsubscribed', email: 'gone@example.com' }),
        suppressionFixture({ id: 's3', reason: 'complained', email: 'spam@example.com' }),
        suppressionFixture({ id: 's4', reason: 'manual', email: 'manual@example.com' }),
      ],
    })
    const user = userEvent.setup()
    renderRouted(routes, { route })

    const remove = await screen.findByRole('button', { name: 'Remove bounce@example.com from the list' })
    expect(screen.getAllByRole('button', { name: /^Remove .* from the list$/ })).toHaveLength(1)
    expect(screen.getByText(/They unsubscribed, so they have to opt in again/)).toBeInTheDocument()
    expect(screen.getByText(/They reported your email as spam/)).toBeInTheDocument()
    expect(screen.getByText(/You unsubscribed this address/)).toBeInTheDocument()

    await user.click(remove)
    const dialog = await screen.findByRole('alertdialog')
    expect(calls.removedSuppressions).toEqual([])
    await user.click(within(dialog).getByRole('button', { name: 'Remove' }))
    await waitFor(() => {
      expect(calls.removedSuppressions).toEqual(['s1'])
    })
  })

  it('a delegate cannot remove a bounce', async () => {
    mockContacts({ suppressions: [suppressionFixture()] })
    renderRouted(routes, {
      route,
      actAs: 'owner-1',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'publish' })],
    })

    expect(await screen.findByText('bounce@example.com')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: /^Remove / })).toBeNull()
    expect(screen.getByText('Only the owner can remove a bounce.')).toBeInTheDocument()
  })

  it('says the address is not kept when no contact has it', async () => {
    mockContacts({ suppressions: [suppressionFixture({ email: null, contact_id: null })] })
    renderRouted(routes, { route })

    expect(await screen.findByText('Address not kept')).toBeInTheDocument()
  })

  it('suppression_not_removable shows its message', async () => {
    mockContacts({ suppressions: [suppressionFixture()] })
    server.use(http.delete(`${API}/api/v1/suppressions/:id`, () => problem(409, 'suppression_not_removable')))
    const user = userEvent.setup()
    renderRouted(routes, { route })

    await user.click(await screen.findByRole('button', { name: 'Remove bounce@example.com from the list' }))
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Remove' }))

    expect(await screen.findByText(/Only a bounced address can be removed/)).toBeInTheDocument()
  })

  it('every status and reason has a label', () => {
    const spec = JSON.parse(readFileSync(join(__dirname, '../../../../backend/openapi.json'), 'utf8')) as {
      components: { schemas: Record<string, { enum: string[] }> }
    }
    const statuses = spec.components.schemas.ContactStatusDto.enum
    const reasons = spec.components.schemas.SuppressionReasonDto.enum
    expect([...CONTACT_STATUSES].sort()).toEqual([...statuses].sort())
    expect([...SUPPRESSION_REASONS].sort()).toEqual([...reasons].sort())
    expect(Object.keys(contacts.status).sort()).toEqual([...statuses].sort())
    expect(Object.keys(contacts.suppressionReason).sort()).toEqual([...reasons].sort())
    // Each reason that stays on the list says why, and the one that can be removed does not need to.
    expect(Object.keys(contacts.suppressions.why).sort()).toEqual(reasons.filter((r) => r !== 'bounced').sort())
  })
})
