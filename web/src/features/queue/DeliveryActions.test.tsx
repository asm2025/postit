import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { accountFixture, delegatedWorkspaceFixture, ownWorkspaceFixture, platformFixture } from '@/test/fixtures'
import { deliveryFixture, jobFixture, mockJobServer } from '@/test/jobsServer'
import { renderRouted } from '@/test/render'
import { actionsFor, type DeliveryState } from './deliveryStates'
import { PublishJobPage } from './PublishJobPage'

const routes = [{ path: '/publish-jobs/:id', element: <PublishJobPage /> }]

function setup(delivery = deliveryFixture({ state: 'failed' })) {
  const s = mockJobServer({ job: jobFixture({ status: 'failed', deliveries: [delivery] }) })
  const view = renderRouted(routes, { route: '/publish-jobs/j1' })
  return { s, user: userEvent.setup(), ...view }
}

const ALL: DeliveryState[] = [
  'pending',
  'claimed',
  'in_flight',
  'processing',
  'outcome_unknown',
  'parked',
  'published',
  'failed',
  'dead_letter',
  'canceled',
  'simulated',
]

describe('actionsFor', () => {
  // Plan 03, "Rescheduling, canceling, and retrying": one row per state.
  const table: Record<DeliveryState, { cancel: boolean; retry: boolean; resolve: boolean }> = {
    pending: { cancel: true, retry: false, resolve: false },
    claimed: { cancel: true, retry: false, resolve: false },
    in_flight: { cancel: true, retry: false, resolve: false },
    processing: { cancel: true, retry: false, resolve: false },
    outcome_unknown: { cancel: false, retry: true, resolve: true },
    parked: { cancel: true, retry: true, resolve: false },
    published: { cancel: false, retry: false, resolve: false },
    failed: { cancel: false, retry: true, resolve: false },
    dead_letter: { cancel: false, retry: true, resolve: true },
    canceled: { cancel: false, retry: false, resolve: false },
    simulated: { cancel: false, retry: false, resolve: false },
  }

  it.each(ALL)('%s offers what the table says', (state) => {
    const a = actionsFor({ state })
    expect({ cancel: a.cancel, retry: a.retry, resolve: a.resolve }).toEqual(table[state])
  })

  it('a parked delivery whose outcome cannot be found out can also be resolved, and needs the second tick', () => {
    const a = actionsFor({ state: 'parked', parked_reason: 'outcome_unresolvable' })
    expect(a).toEqual({ cancel: true, retry: true, agree: false, resolve: true, acknowledgeUnknown: true })
    expect(actionsFor({ state: 'parked', parked_reason: 'quota_exceeded' }).resolve).toBe(false)
  })

  it('a parked smaller-copy delivery offers agreement even with no fresh notices', () => {
    const a = actionsFor({
      state: 'parked',
      parked_reason: 'smaller_copy_not_agreed',
      smaller_copies: [],
    })
    expect({ cancel: a.cancel, retry: a.retry, agree: a.agree }).toEqual({ cancel: true, retry: false, agree: true })
    expect(actionsFor({ state: 'pending', smaller_copies: [] }).agree).toBe(false)
    expect(actionsFor({ state: 'pending', smaller_copies: [{ code: 'image_will_shrink' }] }).agree).toBe(true)
  })

  it('a delivery parked for another reason does not offer agreement, which the server would refuse', () => {
    const a = actionsFor({
      state: 'parked',
      parked_reason: 'quota_exceeded',
      smaller_copies: [{ code: 'image_will_shrink' }],
    })
    expect({ retry: a.retry, agree: a.agree }).toEqual({ retry: true, agree: false })
  })
})

describe('DeliveryActions', () => {
  it.each(ALL)('shows only the buttons the table gives a %s delivery', async (state) => {
    setup(deliveryFixture({ state }))
    const a = actionsFor({ state })

    await screen.findByText('Shop')
    expect(!!screen.queryByRole('button', { name: 'Cancel' })).toBe(a.cancel)
    expect(!!screen.queryByRole('button', { name: 'Try again' })).toBe(a.retry)
    expect(!!screen.queryByRole('button', { name: 'Mark what happened' })).toBe(a.resolve)
  })

  it('retry sends confirm once ticked', async () => {
    const { s, user } = setup()
    await user.click(await screen.findByRole('button', { name: 'Try again' }))
    const dialog = await screen.findByRole('dialog')
    const send = within(dialog).getByRole('button', { name: 'Send again' })
    expect(send).toBeDisabled()
    await user.click(within(dialog).getByRole('checkbox', { name: /send it again for real/ }))
    await user.click(send)

    await waitFor(() => {
      expect(s.calls.retries).toEqual([{ id: 'd1', body: { confirm: true } }])
    })
    expect(within(dialog).queryByRole('checkbox', { name: /may already be live/ })).toBeNull()
  })

  it('an unknown outcome needs both ticks before a retry', async () => {
    const { s, user } = setup(deliveryFixture({ state: 'outcome_unknown' }))
    await user.click(await screen.findByRole('button', { name: 'Try again' }))
    const dialog = await screen.findByRole('dialog')
    const send = within(dialog).getByRole('button', { name: 'Send again' })

    await user.click(within(dialog).getByRole('checkbox', { name: /send it again for real/ }))
    expect(send).toBeDisabled() // the second tick is still missing
    await user.click(within(dialog).getByRole('checkbox', { name: /may already be live/ }))
    await user.click(send)

    await waitFor(() => {
      expect(s.calls.retries).toEqual([{ id: 'd1', body: { confirm: true, acknowledge_outcome_unknown: true } }])
    })
  })

  it('shows the second tick when the server asks for it', async () => {
    const { s, user } = setup(deliveryFixture({ state: 'failed' }))
    s.faults.retry.push({ status: 400, code: 'acknowledgment_required' })
    await user.click(await screen.findByRole('button', { name: 'Try again' }))
    const dialog = await screen.findByRole('dialog')
    await user.click(within(dialog).getByRole('checkbox', { name: /send it again for real/ }))
    await user.click(within(dialog).getByRole('button', { name: 'Send again' }))

    expect(await within(dialog).findByRole('checkbox', { name: /may already be live/ })).toBeInTheDocument()
    expect(within(dialog).getByText('Confirm that you understand the post may already be live.')).toBeInTheDocument()
  })

  it('a missing confirmation is shown again, never swallowed', async () => {
    const { s, user } = setup()
    s.faults.retry.push({ status: 400, code: 'confirmation_required' })
    await user.click(await screen.findByRole('button', { name: 'Try again' }))
    const dialog = await screen.findByRole('dialog')
    const tick = within(dialog).getByRole('checkbox', { name: /send it again for real/ })
    await user.click(tick)
    await user.click(within(dialog).getByRole('button', { name: 'Send again' }))

    expect(await within(dialog).findByText('Confirm that you want to do this first.')).toBeInTheDocument()
    expect(tick).not.toBeChecked()
  })

  it.each([
    ['not_retryable', "This delivery can't be sent again."],
    ['job_active', 'A post is being published to this account. Try again in a minute.'],
  ])('%s shows its message and reads the job once more', async (code, message) => {
    const { s, user } = setup()
    s.faults.retry.push({ status: 409, code })
    await user.click(await screen.findByRole('button', { name: 'Try again' }))
    const dialog = await screen.findByRole('dialog')
    await user.click(within(dialog).getByRole('checkbox', { name: /send it again for real/ }))
    const before = s.calls.gets
    await user.click(within(dialog).getByRole('button', { name: 'Send again' }))

    expect(await within(dialog).findByText(message)).toBeInTheDocument()
    await waitFor(() => {
      expect(s.calls.gets).toBe(before + 1)
    })
    await new Promise((resolve) => setTimeout(resolve, 50))
    expect(s.calls.gets).toBe(before + 1) // once, not in a loop
    expect(s.calls.retries).toHaveLength(1)
  })

  it('a parked smaller-copy delivery with no fresh notices can be cleared', async () => {
    const { s, user } = setup(
      deliveryFixture({
        state: 'parked',
        parked_reason: 'smaller_copy_not_agreed',
        smaller_copies: [],
      }),
    )

    expect(screen.queryByRole('button', { name: 'Try again' })).toBeNull()
    await user.click(await screen.findByRole('button', { name: 'Send smaller copy' }))
    const dialog = await screen.findByRole('dialog')
    expect(within(dialog).getByText(/No photo needs a smaller copy now/)).toBeInTheDocument()
    expect(within(dialog).queryByRole('list')).toBeNull()
    const send = within(dialog).getByRole('button', { name: 'Send post' })
    expect(send).toBeDisabled()
    await user.click(within(dialog).getByRole('checkbox', { name: /send the post for real/ }))
    await user.click(send)

    await waitFor(() => {
      expect(s.calls.agreements).toEqual([{ id: 'd1', body: { confirm: true, media_ids: [] } }])
    })
  })

  it('a delivery parked for a smaller copy offers Send smaller copy, with the photos and sizes, and no Try again', async () => {
    const smaller = [
      {
        code: 'image_will_shrink',
        path: 'media[0]',
        params: { media_id: 'm1', bytes: 5_100_000, max_bytes: 2_000_000 },
      },
      {
        code: 'image_will_shrink',
        path: 'media[1]',
        params: { media_id: 'm2', bytes: 3_000_000, max_bytes: 2_000_000 },
      },
    ]
    const { s, user } = setup(
      deliveryFixture({
        state: 'parked',
        parked_reason: 'smaller_copy_not_agreed',
        smaller_copies: smaller as never,
      }),
    )

    expect(await screen.findByText(/Photo 1 is 5\.1 MB/)).toBeInTheDocument()
    expect(screen.getByText(/Photo 2 is 3 MB/)).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Try again' })).toBeNull()
    await user.click(await screen.findByRole('button', { name: 'Send smaller copy' }))
    const dialog = await screen.findByRole('dialog')
    expect(within(dialog).getByText(/Photo 1 is 5\.1 MB/)).toBeInTheDocument()
    expect(within(dialog).getByText(/Photo 2 is 3 MB/)).toBeInTheDocument()
    const send = within(dialog).getByRole('button', { name: 'Send smaller copy' })
    expect(send).toBeDisabled()
    await user.click(within(dialog).getByRole('checkbox', { name: /send the smaller copies/ }))
    await user.click(send)

    await waitFor(() => {
      expect(s.calls.agreements).toEqual([{ id: 'd1', body: { confirm: true, media_ids: ['m1', 'm2'] } }])
    })
  })

  it.each(['view', 'edit'] as const)('a %s delegate sees no Send smaller copy button', async (level) => {
    mockJobServer({
      accounts: [accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' })],
      platforms: [platformFixture('p1', 'Chirper')],
      job: jobFixture({
        deliveries: [
          deliveryFixture({
            state: 'parked',
            parked_reason: 'smaller_copy_not_agreed',
            smaller_copies: [
              {
                code: 'image_will_shrink',
                path: 'media[0]',
                params: { media_id: 'm1', bytes: 5_100_000, max_bytes: 2_000_000 },
              },
            ] as never,
          }),
        ],
      }),
    })
    renderRouted(routes, {
      route: '/publish-jobs/j1',
      actAs: 'owner',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner', { level })],
    })

    await screen.findByText('Shop')
    expect(screen.queryByRole('button', { name: 'Send smaller copy' })).toBeNull()
  })

  it('resolve sends the chosen outcome', async () => {
    const { s, user } = setup(deliveryFixture({ state: 'outcome_unknown' }))
    await user.click(await screen.findByRole('button', { name: 'Mark what happened' }))
    await user.click(await screen.findByRole('button', { name: 'It is live' }))

    await waitFor(() => {
      expect(s.calls.resolves).toEqual([{ id: 'd1', body: { outcome: 'published' } }])
    })
  })

  it('a refused resolve shows the reason', async () => {
    const { s, user } = setup(deliveryFixture({ state: 'dead_letter' }))
    s.faults.resolve.push({ status: 409, code: 'not_resolvable' })
    await user.click(await screen.findByRole('button', { name: 'Mark what happened' }))
    await user.click(await screen.findByRole('button', { name: 'It did not go out' }))

    expect(await screen.findByText("This delivery can't be marked by hand right now.")).toBeInTheDocument()
  })

  it.each(['in_flight', 'processing'] as const)(
    'cancel is offered for a %s delivery and says what it means',
    async (state) => {
      const { s, user } = setup(deliveryFixture({ state, operation: state === 'processing' ? 'direct' : 'publish' }))
      await user.click(await screen.findByRole('button', { name: 'Cancel' }))

      const dialog = await screen.findByRole('alertdialog')
      expect(
        within(dialog).getByText(state === 'in_flight' ? /may still go out/ : /Mail that was already sent stays sent/),
      ).toBeInTheDocument()
      await user.click(within(dialog).getByRole('button', { name: 'Cancel delivery' }))
      await waitFor(() => {
        expect(s.calls.deliveryCancels).toEqual(['d1'])
      })
    },
  )

  it('a delivery cancel shows the report, including one that could not be canceled', async () => {
    const { s, user } = setup(deliveryFixture({ state: 'processing' }))
    s.answers.cancelReport = { canceled: [], requested: [], not_cancelable: ['d1'] }
    await user.click(await screen.findByRole('button', { name: 'Cancel' }))
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Cancel delivery' }))

    expect(await screen.findByText('A platform is still processing it.')).toBeInTheDocument()
    // It stays as it was, with its actions.
    expect(screen.getByRole('button', { name: 'Cancel' })).toBeInTheDocument()
  })

  it('a native upload the platform holds is explained apart from one still processing', async () => {
    const { s, user } = setup(deliveryFixture({ state: 'processing', remote_publish_at: '2036-07-01T10:00:00Z' }))
    s.answers.cancelReport = { canceled: [], requested: [], not_cancelable: ['d1'] }
    await user.click(await screen.findByRole('button', { name: 'Cancel' }))
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Cancel delivery' }))

    expect(await screen.findByText('The platform holds it, and postit could not take it back.')).toBeInTheDocument()
  })
})
