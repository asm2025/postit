import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { ComposerRoute } from '@/features/compose/ComposerPage'
import { renderRouted } from '@/test/render'
import { documentFixture, emailPost, mockEmailServer } from './emailServer'

const routes = [{ path: '/compose/:postId', element: <ComposerRoute /> }]

function open(opts: Parameters<typeof mockEmailServer>[0] = {}) {
  const s = mockEmailServer({ post: emailPost(documentFixture(), { open_tracking: false }), ...opts })
  const user = userEvent.setup()
  renderRouted(routes, { route: '/compose/p1' })
  return { s, user }
}

const audience = () => screen.findByRole('region', { name: 'Audience' })

describe('AudiencePicker', () => {
  it('audience picker writes lists and tags and keeps open tracking', async () => {
    const { s, user } = open()

    const picker = await audience()
    const lists = within(picker).getByRole('group', { name: /Contact lists/ })
    expect(await within(lists).findByText('12 contacts')).toBeInTheDocument()
    await user.click(within(lists).getByRole('checkbox', { name: /^Customers/ }))
    await user.type(within(picker).getByRole('textbox', { name: /tags/ }), 'vip{Enter}')
    await user.click(screen.getByRole('button', { name: 'Save draft' }))

    await waitFor(() => {
      expect(s.posts.calls.puts).toHaveLength(1)
    })
    const body = s.posts.calls.puts[0]?.body as { patch: Record<string, unknown>; options: Record<string, unknown> }
    expect(body.options).toEqual({ open_tracking: false, lists: ['l2'], tags: ['vip'] })
    expect(body.patch).toEqual({ email: documentFixture() })

    // No tags left is no tag filter: the key goes, the rest stays.
    await user.click(within(picker).getByRole('button', { name: /Remove vip/ }))
    await user.click(within(lists).getByRole('checkbox', { name: /^Newsletter/ }))
    await user.click(screen.getByRole('button', { name: 'Save draft' }))
    await waitFor(() => {
      expect(s.posts.calls.puts).toHaveLength(2)
    })
    expect((s.posts.calls.puts[1]?.body as { options: unknown }).options).toEqual({
      open_tracking: false,
      lists: ['l2', 'l1'],
    })
  })

  it('audience picker shows option_required at options.lists', async () => {
    const { user } = open({
      validations: [
        {
          valid: false,
          violations: [],
          targets: [
            {
              account_id: 'a3',
              violations: [{ code: 'option_required', path: 'options.lists', params: { name: 'lists' } as never }],
            },
          ],
        },
      ],
    })

    const picker = await audience()
    // The legend says the lists are required in words a screen reader announces.
    expect(within(picker).getByRole('group', { name: /Contact lists/ })).toHaveAccessibleName(
      'Contact lists (required)',
    )
    await user.click(screen.getByRole('button', { name: 'Check' }))

    expect(await within(picker).findByText('Choose at least one contact list.')).toBeInTheDocument()
  })

  it('no lists links to the lists page', async () => {
    open({ lists: [] })

    const picker = await audience()
    expect(await within(picker).findByRole('link', { name: 'Create a contact list first' })).toHaveAttribute(
      'href',
      '/contacts/lists',
    )
  })
})
