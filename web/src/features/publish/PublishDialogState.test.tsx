import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { vi } from 'vitest'
import { ComposerRoute } from '@/features/compose/ComposerPage'
import type { FormatSpec } from '@/features/compose/formats'
import { accountFixture, platformFixture, postFixture } from '@/test/fixtures'
import { mockPostsServer } from '@/test/postsServer'
import { renderRouted } from '@/test/render'

const routes = [{ path: '/compose/:postId', element: <ComposerRoute /> }]
const format: FormatSpec = {
  id: 'text',
  media: { aspect_ratios: [], kinds: ['image'], max_count: 4, min_count: 0, mime_types: [], safe_zones: [] },
  text: { max: 280, measure: 'graphemes', required: true },
}
const shop = accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' })

function setup(server: Parameters<typeof mockPostsServer>[0] = {}) {
  const s = mockPostsServer({
    post: postFixture({ id: 'p1', text: 'Hello', targets: ['a1'] }),
    accounts: [shop],
    platforms: [platformFixture('p1', 'Chirper', { formats: [format] })],
    ...server,
  })
  const view = renderRouted(routes, { route: '/compose/p1' })
  return { s, user: userEvent.setup(), ...view }
}

async function open(user: ReturnType<typeof userEvent.setup>) {
  await user.click(await screen.findByRole('button', { name: 'Publish' }))
  const dialog = await screen.findByRole('dialog', { name: 'Publish this post' })
  await waitFor(() => {
    expect(within(dialog).queryByText('Checking the post…')).toBeNull()
  })
  return dialog
}

describe('the publish dialog across openings', () => {
  it('a confirmation tick does not survive closing the dialog', async () => {
    const { user } = setup()
    let dialog = await open(user)
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    expect(within(dialog).getByRole('button', { name: 'Publish now' })).toBeEnabled()
    await user.click(within(dialog).getByRole('button', { name: 'Cancel' }))
    await waitFor(() => {
      expect(screen.queryByRole('dialog')).toBeNull()
    })

    dialog = await open(user)

    expect(within(dialog).getByRole('checkbox', { name: /publishes for real/ })).not.toBeChecked()
    expect(within(dialog).getByRole('button', { name: 'Publish now' })).toBeDisabled()
  })

  it('after a live publish the composer knows where this version went, so the warning shows', async () => {
    const { user } = setup()
    const first = await open(user)
    await user.click(within(first).getByRole('checkbox', { name: /publishes for real/ }))
    await user.click(within(first).getByRole('button', { name: 'Publish now' }))
    await screen.findByText(/Publishing now\./)

    const again = await open(user)

    expect(await within(again).findByText(/This version already went to Shop on/)).toBeInTheDocument()
    // And the tick is not left over from the run before.
    expect(within(again).getByRole('checkbox', { name: /publishes for real/ })).not.toBeChecked()
  })

  it('a time is read in the zone the picker shows, before and after that zone is saved', async () => {
    const spy = vi.spyOn(Intl.DateTimeFormat.prototype, 'resolvedOptions')
    const real = spy.getMockImplementation() ?? ((): Intl.ResolvedDateTimeFormatOptions => ({}) as never)
    spy.mockImplementation(function (this: Intl.DateTimeFormat) {
      return { ...real.call(this), timeZone: 'Europe/Berlin' }
    })
    const { s, user } = setup({ timezone: 'UTC' })
    const dialog = await open(user)
    await user.click(within(dialog).getByRole('radio', { name: 'Later' }))
    await user.type(within(dialog).getByLabelText('Date'), '2036-06-01')
    await user.type(within(dialog).getByLabelText('Time'), '10:00')
    await waitFor(() => {
      // The account is still on UTC, but the picker shows Europe/Berlin: the time means Berlin.
      expect(s.calls.validates.at(-1)?.body).toMatchObject({
        at: { local: '2036-06-01T10:00:00', zone: 'Europe/Berlin' },
      })
    })

    await user.click(await within(dialog).findByRole('button', { name: 'Save Europe/Berlin' }))

    await waitFor(() => {
      expect(s.calls.validates.at(-1)?.body).toMatchObject({
        at: { local: '2036-06-01T10:00:00', zone: 'Europe/Berlin' },
      })
    })
    // Saving does not hide the zone in force.
    expect(within(dialog).getByRole('combobox', { name: 'Time zone' })).toBeInTheDocument()
    vi.restoreAllMocks()
  })

  it('a time that does not exist is explained and cannot be sent', async () => {
    const { user } = setup({
      timezone: 'Europe/Paris',
      validations: [
        { valid: true, violations: [], targets: [] },
        {
          valid: false,
          violations: [
            {
              code: 'schedule_time_nonexistent',
              path: 'at',
              params: { local: '2036-03-30T02:30:00', zone: 'Europe/Paris' } as never,
            },
          ],
          targets: [],
        },
      ],
    })
    const dialog = await open(user)
    await user.click(within(dialog).getByRole('radio', { name: 'Later' }))
    await user.type(within(dialog).getByLabelText('Date'), '2036-03-30')
    await user.type(within(dialog).getByLabelText('Time'), '02:30')

    // The wall-clock time reads as a date and time, never the raw 2036-03-30T02:30:00.
    expect(
      await within(dialog).findByText("Mar 30, 2036, 2:30 AM doesn't exist in Europe/Paris", { exact: false }),
    ).toBeInTheDocument()
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    expect(within(dialog).getByRole('button', { name: 'Schedule it' })).toBeDisabled()
  })

  it('a time in the past is a violation, never a silent "now"', async () => {
    const { user } = setup({
      validations: [
        { valid: true, violations: [], targets: [] },
        { valid: false, violations: [{ code: 'schedule_in_past', path: 'at' }], targets: [] },
      ],
    })
    const dialog = await open(user)
    await user.click(within(dialog).getByRole('radio', { name: 'Later' }))
    await user.type(within(dialog).getByLabelText('Date'), '2001-01-01')
    await user.type(within(dialog).getByLabelText('Time'), '10:00')

    expect(await within(dialog).findByText("Pick a time that hasn't passed yet.")).toBeInTheDocument()
    expect(within(dialog).queryByRole('button', { name: 'Publish now' })).toBeNull()
  })

  it('the notice says when it was scheduled in the saved zone', async () => {
    const { user } = setup({ timezone: 'Pacific/Auckland' })
    const dialog = await open(user)
    await user.click(within(dialog).getByRole('radio', { name: 'Later' }))
    await user.type(within(dialog).getByLabelText('Date'), '2036-06-01')
    await user.type(within(dialog).getByLabelText('Time'), '21:30')
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    await waitFor(() => {
      expect(within(dialog).getByRole('button', { name: 'Schedule it' })).toBeEnabled()
    })
    await user.click(within(dialog).getByRole('button', { name: 'Schedule it' }))

    // The server answers 09:30 UTC, which is 9:30 PM in Auckland.
    expect(await screen.findByText(/Scheduled for .*9:30\s?PM/)).toBeInTheDocument()
  })
})
