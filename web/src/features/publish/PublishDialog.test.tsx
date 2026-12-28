import { act, fireEvent, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { afterAll, afterEach, beforeAll, beforeEach, vi } from 'vitest'
import { ComposerRoute } from '@/features/compose/ComposerPage'
import type { FormatSpec } from '@/features/compose/formats'
import {
  accountFixture,
  delegatedWorkspaceFixture,
  ownWorkspaceFixture,
  platformFixture,
  postFixture,
} from '@/test/fixtures'
import { createTestClock } from '@/test/clock'
import { mockPostsServer } from '@/test/postsServer'
import { renderRouted } from '@/test/render'

const routes = [{ path: '/compose/:postId', element: <ComposerRoute /> }]

const format: FormatSpec = {
  id: 'text',
  media: { aspect_ratios: [], kinds: ['image'], max_count: 4, min_count: 0, mime_types: [], safe_zones: [] },
  text: { max: 280, measure: 'graphemes', required: true },
}
const chirper = platformFixture('p1', 'Chirper', {
  formats: [format],
  capabilities: ['native_scheduler'],
  native_schedule: { min_lead_secs: 60, max_lead_secs: 30 * 86_400 },
})
const pixel = platformFixture('p2', 'Pixelfed', { formats: [format] })
const shop = accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' })
const cafe = accountFixture({ id: 'a2', display_name: 'Café', platform: 'p2' })

const draftPost = (over = {}) => postFixture({ id: 'p1', text: 'Hello', targets: ['a1'], ...over })

async function openDialog(user: ReturnType<typeof userEvent.setup>) {
  await user.click(await screen.findByRole('button', { name: 'Publish' }))
  return await screen.findByRole('dialog', { name: 'Publish this post' })
}

const ready = async (dialog: HTMLElement) => {
  await waitFor(() => {
    expect(within(dialog).queryByText('Checking the post…')).toBeNull()
  })
}

function setup(server: Parameters<typeof mockPostsServer>[0] = {}, opts: Parameters<typeof renderRouted>[1] = {}) {
  const s = mockPostsServer({
    post: draftPost(),
    accounts: [shop, cafe],
    platforms: [chirper, pixel],
    ...server,
  })
  const view = renderRouted(routes, { route: '/compose/p1', ...opts })
  return { s, user: userEvent.setup(), ...view }
}

describe('PublishDialog', () => {
  it('publishing now sends confirm only for a live run, with the post ETag', async () => {
    const { s, user } = setup()
    const etag = s.etag()
    const dialog = await openDialog(user)
    await ready(dialog)

    const go = within(dialog).getByRole('button', { name: 'Publish now' })
    expect(go).toBeDisabled() // the tick comes first
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real to 1 account/ }))
    await user.click(go)

    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(1)
    })
    expect(s.calls.publishes[0]).toMatchObject({
      id: 'p1',
      ifMatch: etag,
      body: { targets: ['a1'], native_schedule: false, dry_run: false, confirm: true },
    })
    expect(s.calls.publishes[0]?.body).not.toHaveProperty('at')
    // A success shows the notice above the editor, with a link to the job.
    expect(await screen.findByText(/Publishing now\./)).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'See the job' })).toHaveAttribute('href', '/publish-jobs/j1')
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('a tick confirms only what it was given for: changing the targets or the test run asks again', async () => {
    const { user } = setup({ post: draftPost({ targets: ['a1', 'a2'] }) })
    const dialog = await openDialog(user)
    await user.click(within(dialog).getByRole('checkbox', { name: 'Café' }))
    await ready(dialog)
    const tick = () => within(dialog).getByRole('checkbox', { name: /publishes for real/ })

    await user.click(tick())
    expect(tick()).toBeChecked()
    await user.click(within(dialog).getByRole('checkbox', { name: 'Café' }))
    expect(tick()).not.toBeChecked()

    await user.click(tick())
    const dryRun = within(dialog).getByRole('switch', { name: 'Test run: nothing is posted' })
    await user.click(dryRun)
    await user.click(dryRun)
    expect(tick()).not.toBeChecked()
  })

  it('a check held back by a 429 runs again once Retry-After has passed', async () => {
    const clock = createTestClock(Date.now())
    const { s, user } = setup({}, { clock })
    s.faults.validate.push({ status: 429, code: 'rate_limited', retryAfter: 5 })
    await user.click(await screen.findByRole('button', { name: 'Publish' }))
    const dialog = await screen.findByRole('dialog', { name: 'Publish this post' })

    expect(await within(dialog).findByText('Checks are paused for 5 s.')).toBeInTheDocument()
    await waitFor(() => {
      expect(clock.pending()).toBeGreaterThan(0)
    })
    act(() => {
      clock.advance(5_000)
    })
    await waitFor(() => {
      expect(s.calls.validates).toHaveLength(2)
    })
    await ready(dialog)
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    expect(within(dialog).getByRole('button', { name: 'Publish now' })).toBeEnabled()
  })

  it('a test run needs no tick and sends no confirm', async () => {
    const { s, user } = setup()
    const dialog = await openDialog(user)
    await ready(dialog)

    await user.click(within(dialog).getByRole('switch', { name: 'Test run: nothing is posted' }))
    expect(within(dialog).queryByRole('checkbox', { name: /publishes for real/ })).toBeNull()
    await user.click(within(dialog).getByRole('button', { name: 'Run a test' }))

    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(1)
    })
    expect(s.calls.publishes[0]?.body).toMatchObject({ dry_run: true })
    expect(s.calls.publishes[0]?.body).not.toHaveProperty('confirm')
    expect(await screen.findByText(/Test run started\./)).toBeInTheDocument()
  })

  it('edit level can only dry-run', async () => {
    const { s, user } = setup(
      {},
      {
        actAs: 'owner-1',
        workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'edit' })],
      },
    )
    const dialog = await openDialog(user)
    await ready(dialog)

    const dry = within(dialog).getByRole('switch', { name: 'Test run: nothing is posted' })
    expect(dry).toBeChecked()
    expect(dry).toBeDisabled()
    expect(within(dialog).getByText('You can test posts; publishing needs the publish level.')).toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Run a test' }))
    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(1)
    })
    expect(s.calls.publishes[0]?.body).toMatchObject({ dry_run: true })
  })

  it('names an account the same version already went to', async () => {
    const post = draftPost({
      version: 3,
      last_published: [{ account_id: 'a1', post_version: 3, published_at: '2030-02-03T10:00:00Z' }],
    })
    const { user } = setup({ post })
    const dialog = await openDialog(user)

    expect(await within(dialog).findByText('This version already went to Shop on Feb 3, 2030.')).toBeInTheDocument()
  })

  it('an older version published earlier is not a warning', async () => {
    const post = draftPost({
      version: 3,
      last_published: [{ account_id: 'a1', post_version: 2, published_at: '2030-02-03T10:00:00Z' }],
    })
    const { user } = setup({ post })
    const dialog = await openDialog(user)
    await ready(dialog)

    expect(within(dialog).queryByText(/already went to/)).toBeNull()
  })

  it('scheduling later sends the local time with the saved zone', async () => {
    const { s, user } = setup({ timezone: 'Europe/Paris' })
    const dialog = await openDialog(user)
    await user.click(within(dialog).getByRole('radio', { name: 'Later' }))
    await user.type(within(dialog).getByLabelText('Date'), '2036-06-01')
    await user.type(within(dialog).getByLabelText('Time'), '09:30')
    await ready(dialog)
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    await waitFor(() => {
      expect(within(dialog).getByRole('button', { name: 'Schedule it' })).toBeEnabled()
    })
    await user.click(within(dialog).getByRole('button', { name: 'Schedule it' }))

    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(1)
    })
    expect(s.calls.publishes[0]?.body).toMatchObject({ at: { local: '2036-06-01T09:30:00', zone: 'Europe/Paris' } })
    // The check ran for that very time.
    expect(s.calls.validates.at(-1)?.body).toMatchObject({ at: { local: '2036-06-01T09:30:00', zone: 'Europe/Paris' } })
    expect(await screen.findByText(/Scheduled for/)).toBeInTheDocument()
  })

  it('a post the platform holds until its time says when it goes out, not that it is going out now', async () => {
    const { s, user } = setup({ timezone: 'Europe/Paris' })
    const dialog = await openDialog(user)
    await user.click(within(dialog).getByRole('radio', { name: 'Later' }))
    await user.type(within(dialog).getByLabelText('Date'), '2036-06-01')
    await user.type(within(dialog).getByLabelText('Time'), '09:30')
    await user.click(await within(dialog).findByRole('switch', { name: /hold/i }))
    await ready(dialog)
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    await waitFor(() => {
      expect(within(dialog).getByRole('button', { name: 'Schedule it' })).toBeEnabled()
    })
    await user.click(within(dialog).getByRole('button', { name: 'Schedule it' }))

    expect(await screen.findByText(/Scheduled for/)).toBeInTheDocument()
    expect(screen.queryByText(/Publishing now/)).toBeNull()
    expect(s.calls.publishes[0]?.body).toMatchObject({ native_schedule: true })
  })

  it('an ambiguous time asks for the offset and resends an instant', async () => {
    const { s, user } = setup({
      timezone: 'Europe/Paris',
      validations: [
        { valid: true, violations: [], targets: [] }, // the check that runs when the dialog opens
        {
          valid: false,
          violations: [
            {
              code: 'schedule_time_ambiguous',
              path: 'at',
              params: {
                local: '2036-10-26T02:30:00',
                zone: 'Europe/Paris',
                earliest_offset: '+02:00',
                latest_offset: '+01:00',
              } as never,
            },
          ],
          targets: [],
        },
      ],
    })
    const dialog = await openDialog(user)
    await user.click(within(dialog).getByRole('radio', { name: 'Later' }))
    await user.type(within(dialog).getByLabelText('Date'), '2036-10-26')
    await user.type(within(dialog).getByLabelText('Time'), '02:30')

    const choice = await within(dialog).findByRole('button', { name: '+01:00' })
    expect(within(dialog).getByRole('button', { name: 'Schedule it' })).toBeDisabled()
    await user.click(choice)

    await waitFor(() => {
      expect(s.calls.validates.at(-1)?.body).toMatchObject({ at: '2036-10-26T02:30:00+01:00' })
    })
    await waitFor(() => {
      expect(within(dialog).queryByRole('button', { name: '+01:00' })).toBeNull()
    })
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    await user.click(within(dialog).getByRole('button', { name: 'Schedule it' }))
    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(1)
    })
    expect(s.calls.publishes[0]?.body).toMatchObject({ at: '2036-10-26T02:30:00+01:00' })
  })

  it('shows which targets the platform holds and which postit sends', async () => {
    const post = draftPost({ targets: ['a1', 'a2'] })
    const { user } = setup({ post })
    const dialog = await openDialog(user)
    await user.click(within(dialog).getByRole('radio', { name: 'Later' }))
    const when = new Date(Date.now() + 3 * 86_400_000)
    await user.type(within(dialog).getByLabelText('Date'), when.toISOString().slice(0, 10))
    await user.type(within(dialog).getByLabelText('Time'), '12:00')

    await user.click(await within(dialog).findByRole('switch', { name: 'Let platforms hold the post until then' }))

    const line = (name: RegExp) => (_: string, el: Element | null) => el?.tagName === 'LI' && name.test(el.textContent)
    expect(await within(dialog).findByText(line(/Shop.*Held by Chirper/))).toBeInTheDocument()
    expect(within(dialog).getByText(line(/Café.*Sent by postit at that time/))).toBeInTheDocument()
  })

  it('violations disable the button and are listed', async () => {
    const { user } = setup({
      validations: [
        {
          valid: false,
          violations: [],
          targets: [
            {
              account_id: 'a1',
              violations: [{ code: 'text_too_long', path: 'text', params: { actual: 300, max: 280 } as never }],
            },
          ],
        },
      ],
    })
    const dialog = await openDialog(user)

    expect(await within(dialog).findByText('The text is 300 characters; this platform allows 280.')).toBeInTheDocument()
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    expect(within(dialog).getByRole('button', { name: 'Publish now' })).toBeDisabled()
  })

  it('shows the format and the consent an account was given', async () => {
    const post = draftPost({
      overrides: [{ account_id: 'a1', patch: {}, options: { ack: true } as never, updated_at: 'x' }],
    })
    const { user } = setup({
      post,
      publishOptions: {
        a1: {
          type: 'object',
          properties: {
            ack: {
              type: 'boolean',
              'x-postit-label': { key: 'p1.ack', en: 'Acknowledge' },
              'x-postit-consent-text': { key: 'p1.ackText', en: 'I have the right to post this.' },
            },
          },
          additionalProperties: false,
        },
      },
      validations: [{ valid: true, violations: [], targets: [{ account_id: 'a1', format: 'text', violations: [] }] }],
    })
    const dialog = await openDialog(user)

    expect(await within(dialog).findByText('Agreed for Shop: I have the right to post this.')).toBeInTheDocument()
    expect(await within(dialog).findByText('Text post')).toBeInTheDocument()
  })

  it('a changed post reloads the composer and asks again on the new ETag', async () => {
    const { s, user } = setup()
    const dialog = await openDialog(user)
    await ready(dialog)
    s.externalEdit({ text: 'theirs' })
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    await user.click(within(dialog).getByRole('button', { name: 'Publish now' }))

    expect(
      await screen.findByText('This post changed elsewhere. Check it again before publishing.'),
    ).toBeInTheDocument()
    await waitFor(() => {
      expect(screen.getByLabelText('What do you want to say?')).toHaveValue('theirs')
    })
    expect(s.calls.publishes).toHaveLength(1) // nothing was resent on its own
    const again = await screen.findByRole('dialog', { name: 'Publish this post' })
    await waitFor(() => {
      expect(within(again).queryByText('Checking the post…')).toBeNull()
    })
    await user.click(within(again).getByRole('checkbox', { name: /publishes for real/ }))
    await user.click(within(again).getByRole('button', { name: 'Publish now' }))
    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(2)
    })
    expect(s.calls.publishes[1]?.ifMatch).toBe(s.etag())
  })

  it('a post still publishing links to the queue', async () => {
    const { s, user } = setup()
    s.faults.publish.push({ status: 409, code: 'post_locked' })
    const dialog = await openDialog(user)
    await ready(dialog)
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    await user.click(within(dialog).getByRole('button', { name: 'Publish now' }))

    expect(await within(dialog).findByText(/This post is still publishing/)).toBeInTheDocument()
    expect(within(dialog).getByRole('link', { name: 'Open the queue' })).toHaveAttribute('href', '/queue?post=p1')
  })

  it('a refusal the server still sends is shown', async () => {
    const { s, user } = setup()
    s.faults.publish.push({ status: 403, code: 'account_not_in_scope' })
    const dialog = await openDialog(user)
    await ready(dialog)
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    await user.click(within(dialog).getByRole('button', { name: 'Publish now' }))

    expect(await within(dialog).findByText("That would affect accounts you don't have access to.")).toBeInTheDocument()
  })

  it('an unset zone with another browser zone shows the zone question', async () => {
    const spy = vi.spyOn(Intl.DateTimeFormat.prototype, 'resolvedOptions')
    const real = spy.getMockImplementation() ?? ((): Intl.ResolvedDateTimeFormatOptions => ({}) as never)
    spy.mockImplementation(function (this: Intl.DateTimeFormat) {
      return { ...real.call(this), timeZone: 'America/Chicago' }
    })
    const { user } = setup({ timezone: null })
    const dialog = await openDialog(user)

    await user.click(within(dialog).getByRole('radio', { name: 'Later' }))

    expect(await within(dialog).findByRole('combobox', { name: 'Time zone' })).toBeInTheDocument()
    vi.restoreAllMocks()
  })

  it('a saved UTC is respected over the browser zone', async () => {
    const spy = vi.spyOn(Intl.DateTimeFormat.prototype, 'resolvedOptions')
    const real = spy.getMockImplementation() ?? ((): Intl.ResolvedDateTimeFormatOptions => ({}) as never)
    spy.mockImplementation(function (this: Intl.DateTimeFormat) {
      return { ...real.call(this), timeZone: 'America/Chicago' }
    })
    const { s, user } = setup({ timezone: 'UTC' })
    const dialog = await openDialog(user)
    await user.click(within(dialog).getByRole('radio', { name: 'Later' }))

    expect(within(dialog).queryByRole('combobox', { name: 'Time zone' })).toBeNull()
    await user.type(within(dialog).getByLabelText('Date'), '2036-06-01')
    await user.type(within(dialog).getByLabelText('Time'), '10:00')
    await waitFor(() => {
      expect(s.calls.validates.at(-1)?.body).toMatchObject({
        at: { local: '2036-06-01T10:00:00', zone: 'UTC' },
      })
    })
    vi.restoreAllMocks()
  })

  it('a saved zone gets no zone question', async () => {
    const { user } = setup({ timezone: 'Europe/Paris' })
    const dialog = await openDialog(user)

    await user.click(within(dialog).getByRole('radio', { name: 'Later' }))

    expect(within(dialog).queryByRole('combobox', { name: 'Time zone' })).toBeNull()
  })

  it('shows a smaller copy notice above the confirmation tick', async () => {
    const bluesky = platformFixture('p1', 'Bluesky', { formats: [format] })
    const { user } = setup({
      platforms: [bluesky, pixel],
      validations: [
        {
          valid: true,
          violations: [],
          targets: [
            {
              account_id: 'a1',
              format: 'image',
              violations: [],
              notices: [
                {
                  code: 'image_will_shrink',
                  path: 'media[1]',
                  params: {
                    media_id: 'm2',
                    bytes: 5_100_000,
                    pixels: 25_000_000,
                    max_bytes: 2_000_000,
                  } as never,
                },
              ],
            },
          ],
        },
      ],
    })
    const dialog = await openDialog(user)

    const notice = await within(dialog).findByText(
      'Photo 2 is 5.1 MB. Bluesky accepts up to 2 MB, so a smaller copy will be sent. The photo in your library is not changed.',
    )
    const tick = within(dialog).getByRole('checkbox', { name: /publishes for real/ })
    expect(notice.compareDocumentPosition(tick) & Node.DOCUMENT_POSITION_FOLLOWING).not.toBe(0)
  })

  it('words a pixel limit in megapixels', async () => {
    const bluesky = platformFixture('p1', 'Bluesky', { formats: [format] })
    const { user } = setup({
      platforms: [bluesky, pixel],
      validations: [
        {
          valid: true,
          violations: [],
          targets: [
            {
              account_id: 'a1',
              format: 'image',
              violations: [],
              notices: [
                {
                  code: 'image_will_shrink',
                  path: 'media[0]',
                  params: {
                    media_id: 'm1',
                    bytes: 1_500_000,
                    pixels: 50_100_000,
                    max_pixels: 8_300_000,
                  } as never,
                },
              ],
            },
          ],
        },
      ],
    })
    const dialog = await openDialog(user)

    expect(
      await within(dialog).findByText(
        'Photo 1 is 50.1 megapixels. Bluesky accepts up to 8.3 megapixels, so a smaller copy will be sent. The photo in your library is not changed.',
      ),
    ).toBeInTheDocument()
  })

  it('sends exactly the photos whose notices it shows', async () => {
    const chirper = platformFixture('p1', 'Chirper', { formats: [format] })
    const pixel = platformFixture('p2', 'Pixelfed', { formats: [format] })
    const notice = (media: string, path: string, bytes: number) => ({
      code: 'image_will_shrink' as const,
      path,
      params: { media_id: media, bytes, max_bytes: 2_000_000 } as never,
    })
    const { s, user } = setup({
      post: draftPost({ targets: ['a2', 'a1'] }),
      platforms: [chirper, pixel],
      validations: [
        {
          valid: true,
          violations: [],
          targets: [
            { account_id: 'a2', format: 'image', violations: [], notices: [notice('m2', 'media[1]', 3_000_000)] },
            { account_id: 'a1', format: 'image', violations: [], notices: [notice('m1', 'media[0]', 5_100_000)] },
          ],
        },
      ],
    })
    const dialog = await openDialog(user)
    expect(await within(dialog).findByText(/Photo 1 is 5\.1 MB/)).toBeInTheDocument()
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    await user.click(within(dialog).getByRole('button', { name: 'Publish now' }))

    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(1)
    })
    expect(s.calls.publishes[0]?.body).toMatchObject({
      smaller_copies: [
        { account_id: 'a2', media_id: 'm2' },
        { account_id: 'a1', media_id: 'm1' },
      ],
    })
  })

  it('unticking an account drops its photos from the agreement', async () => {
    const chirper = platformFixture('p1', 'Chirper', { formats: [format] })
    const pixel = platformFixture('p2', 'Pixelfed', { formats: [format] })
    const notice = (media: string, path: string, bytes: number) => ({
      code: 'image_will_shrink' as const,
      path,
      params: { media_id: media, bytes, max_bytes: 2_000_000 } as never,
    })
    const both = {
      valid: true,
      violations: [],
      targets: [
        { account_id: 'a1', format: 'image' as const, violations: [], notices: [notice('m1', 'media[0]', 5_100_000)] },
        { account_id: 'a2', format: 'image' as const, violations: [], notices: [notice('m2', 'media[1]', 3_000_000)] },
      ],
    }
    const { s, user } = setup({
      post: draftPost({ targets: ['a1', 'a2'] }),
      platforms: [chirper, pixel],
      validations: [both, both],
    })
    const dialog = await openDialog(user)
    expect(await within(dialog).findByText(/Photo 2 is 3 MB/)).toBeInTheDocument()
    await user.click(within(dialog).getByRole('checkbox', { name: 'Café' }))
    await waitFor(() => {
      expect(s.calls.validates.length).toBeGreaterThanOrEqual(2)
    })
    await ready(dialog)
    expect(within(dialog).queryByText(/Photo 2 is 3 MB/)).toBeNull()
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    await user.click(within(dialog).getByRole('button', { name: 'Publish now' }))

    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(1)
    })
    expect(s.calls.publishes[0]?.body).toMatchObject({
      targets: ['a1'],
      smaller_copies: [{ account_id: 'a1', media_id: 'm1' }],
    })
  })

  it('a photo swapped while the dialog is open asks again and agrees only the new photo', async () => {
    const bluesky = platformFixture('p1', 'Bluesky', { formats: [format] })
    const notice = (media: string, bytes: number) => ({
      code: 'image_will_shrink' as const,
      path: 'media[0]',
      params: { media_id: media, bytes, max_bytes: 2_000_000 } as never,
    })
    const first = {
      valid: true,
      violations: [],
      targets: [
        {
          account_id: 'a1',
          format: 'image' as const,
          violations: [],
          notices: [notice('m1', 5_100_000)],
        },
      ],
    }
    const second = {
      valid: true,
      violations: [],
      targets: [
        {
          account_id: 'a1',
          format: 'image' as const,
          violations: [],
          notices: [notice('m2', 6_000_000)],
        },
      ],
    }
    const { s, user } = setup({
      post: draftPost({ media: [{ media_id: 'm1', position: 0, alt_text: null }] }),
      platforms: [bluesky, pixel],
      validations: [first, second],
    })
    const dialog = await openDialog(user)
    expect(await within(dialog).findByText(/Photo 1 is 5\.1 MB/)).toBeInTheDocument()
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    s.externalEdit({ media: [{ media_id: 'm2', position: 0, alt_text: null }] })
    await user.click(within(dialog).getByRole('button', { name: 'Publish now' }))
    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(1)
    })

    const again = await screen.findByRole('dialog', { name: 'Publish this post' })
    expect(await within(again).findByText(/Photo 1 is 6 MB/, {}, { timeout: 3000 })).toBeInTheDocument()
    expect(within(again).queryByText(/Photo 1 is 5\.1 MB/)).toBeNull()
    const tick = within(again).getByRole('checkbox', { name: /publishes for real/ })
    expect(tick).not.toBeChecked()
    expect(within(again).getByRole('button', { name: 'Publish now' })).toBeDisabled()

    await user.click(tick)
    await user.click(within(again).getByRole('button', { name: 'Publish now' }))
    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(2)
    })
    expect(s.calls.publishes[1]?.body).toMatchObject({
      smaller_copies: [{ account_id: 'a1', media_id: 'm2' }],
    })
  })

  it('an account added while the dialog is open asks again and agrees only its shown photo', async () => {
    const bluesky = platformFixture('p1', 'Bluesky', { formats: [format] })
    const pixelfed = platformFixture('p2', 'Pixelfed', { formats: [format] })
    const notice = (media: string, bytes: number) => ({
      code: 'image_will_shrink' as const,
      path: 'media[0]',
      params: { media_id: media, bytes, max_bytes: 2_000_000 } as never,
    })
    const first = {
      valid: true,
      violations: [],
      targets: [
        {
          account_id: 'a1',
          format: 'image' as const,
          violations: [],
          notices: [notice('m1', 5_100_000)],
        },
      ],
    }
    const second = {
      valid: true,
      violations: [],
      targets: [
        {
          account_id: 'a1',
          format: 'image' as const,
          violations: [],
          notices: [notice('m1', 5_100_000)],
        },
        {
          account_id: 'a2',
          format: 'image' as const,
          violations: [],
          notices: [notice('m2', 6_000_000)],
        },
      ],
    }
    const { s, user } = setup({
      post: draftPost({
        targets: ['a1'],
        media: [{ media_id: 'm1', position: 0, alt_text: null }],
      }),
      accounts: [shop, cafe],
      platforms: [bluesky, pixelfed],
      validations: [first, second],
    })
    const dialog = await openDialog(user)
    expect(await within(dialog).findByText(/Photo 1 is 5\.1 MB/)).toBeInTheDocument()
    await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
    s.externalEdit({ targets: ['a1', 'a2'] })
    await user.click(within(dialog).getByRole('button', { name: 'Publish now' }))
    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(1)
    })

    const again = await screen.findByRole('dialog', { name: 'Publish this post' })
    expect(await within(again).findByText(/Photo 1 is 6 MB/, {}, { timeout: 3000 })).toBeInTheDocument()
    const tick = within(again).getByRole('checkbox', { name: /publishes for real/ })
    expect(tick).not.toBeChecked()
    expect(within(again).getByRole('button', { name: 'Publish now' })).toBeDisabled()

    await user.click(tick)
    await user.click(within(again).getByRole('button', { name: 'Publish now' }))
    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(2)
    })
    expect(s.calls.publishes[1]?.body).toMatchObject({
      targets: ['a1', 'a2'],
      smaller_copies: [
        { account_id: 'a1', media_id: 'm1' },
        { account_id: 'a2', media_id: 'm2' },
      ],
    })
  })

  it('a 409 smaller_copies_not_confirmed replaces the check and clears the tick without resending', async () => {
    const chirper = platformFixture('p1', 'Chirper', { formats: [format] })
    const pixel = platformFixture('p2', 'Pixelfed', { formats: [format] })
    const notice = (media: string, path: string, bytes: number) => ({
      code: 'image_will_shrink' as const,
      path,
      params: { media_id: media, bytes, max_bytes: 2_000_000 } as never,
    })
    const initial = {
      valid: true,
      violations: [],
      targets: [
        {
          account_id: 'a1',
          format: 'image' as const,
          violations: [],
          notices: [notice('m1', 'media[0]', 5_100_000)],
        },
      ],
    }
    const fresh = {
      valid: true,
      violations: [],
      targets: [
        {
          account_id: 'a1',
          format: 'image' as const,
          violations: [],
          notices: [notice('m2', 'media[1]', 6_000_000)],
        },
      ],
    }
    const { s, user } = setup({
      platforms: [chirper, pixel],
      validations: [initial],
    })
    s.faults.publish.push({ status: 409, code: 'smaller_copies_not_confirmed', check: fresh })
    const dialog = await openDialog(user)
    expect(await within(dialog).findByText(/Photo 1 is 5\.1 MB/)).toBeInTheDocument()
    const tick = within(dialog).getByRole('checkbox', { name: /publishes for real/ })
    await user.click(tick)
    await user.click(within(dialog).getByRole('button', { name: 'Publish now' }))

    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(1)
    })
    expect(await within(dialog).findByText(/Photo 2 is 6 MB/)).toBeInTheDocument()
    expect(within(dialog).queryByText(/Photo 1 is 5\.1 MB/)).toBeNull()
    expect(tick).not.toBeChecked()
    expect(within(dialog).getByRole('button', { name: 'Publish now' })).toBeDisabled()
    await new Promise((resolve) => setTimeout(resolve, 100))
    expect(s.calls.publishes).toHaveLength(1)
    expect(s.calls.validates).toHaveLength(1)

    // A person ticks again; now the fresh photos are sent.
    await user.click(tick)
    await user.click(within(dialog).getByRole('button', { name: 'Publish now' }))
    await waitFor(() => {
      expect(s.calls.publishes).toHaveLength(2)
    })
    expect(s.calls.publishes[1]?.body).toMatchObject({
      smaller_copies: [{ account_id: 'a1', media_id: 'm2' }],
    })
  })

  describe.each(['ltr', 'rtl'] as const)('in %s', (dir) => {
    beforeEach(() => {
      document.documentElement.dir = dir
    })
    afterEach(() => {
      document.documentElement.dir = 'ltr'
    })

    it('renders with logical classes and account names in their own direction', async () => {
      const { user } = setup()
      const dialog = await openDialog(user)
      await ready(dialog)

      expect(within(dialog).getAllByText('Shop')[0]).toHaveAttribute('dir', 'auto')
      expect(dialog.innerHTML).not.toMatch(/(^|\s)(left|right|ml|mr|pl|pr)-/)
    })
  })

  describe.each(['ltr', 'rtl'] as const)('a new post from a calendar slot (%s)', (dir) => {
    const originalTz = process.env.TZ
    beforeAll(() => {
      process.env.TZ = 'America/Los_Angeles'
    })
    afterAll(() => {
      process.env.TZ = originalTz
    })
    beforeEach(() => {
      document.documentElement.dir = dir
    })
    afterEach(() => {
      document.documentElement.dir = 'ltr'
    })

    const NOW = Date.parse('2026-12-20T03:00:00Z')

    function setupAt(at: string, route = `/compose/p1?at=${at}`) {
      const clock = createTestClock(NOW)
      return { clock, ...setup({ timezone: 'Asia/Tokyo' }, { route, clock }) }
    }

    it('opens on Later with the slot date and time, and schedules nothing without the tick', async () => {
      const { s, user } = setupAt('2026-12-21T09:15')
      const dialog = await openDialog(user)

      await waitFor(() => {
        expect(within(dialog).getByRole('radio', { name: 'Later' })).toBeChecked()
      })
      expect(within(dialog).getByLabelText('Date')).toHaveValue('2026-12-21')
      expect(within(dialog).getByLabelText('Time')).toHaveValue('09:15')
      await ready(dialog)
      await waitFor(() => {
        expect(s.calls.validates.at(-1)?.body).toMatchObject({
          at: { local: '2026-12-21T09:15:00', zone: 'Asia/Tokyo' },
        })
      })
      expect(within(dialog).getByRole('button', { name: 'Schedule it' })).toBeDisabled()
      expect(s.calls.publishes).toHaveLength(0)
    })

    it('lets the user change the time and go back to Now', async () => {
      const { s, user, clock } = setupAt('2026-12-21T09:15')
      const dialog = await openDialog(user)
      await waitFor(() => {
        expect(within(dialog).getByRole('radio', { name: 'Later' })).toBeChecked()
      })

      fireEvent.change(within(dialog).getByLabelText('Time'), { target: { value: '10:30' } })
      act(() => {
        clock.advance(800)
      })
      await waitFor(() => {
        expect(s.calls.validates.at(-1)?.body).toMatchObject({
          at: { local: '2026-12-21T10:30:00', zone: 'Asia/Tokyo' },
        })
      })
      expect(within(dialog).getByLabelText('Time')).toHaveValue('10:30')

      await user.click(within(dialog).getByRole('radio', { name: 'Now' }))
      act(() => {
        clock.advance(800)
      })
      await waitFor(() => {
        expect(within(dialog).queryByLabelText('Date')).toBeNull()
      })
      await waitFor(() => {
        expect(s.calls.validates.at(-1)?.body).not.toHaveProperty('at')
      })
      expect(within(dialog).getByRole('button', { name: 'Publish now' })).toBeInTheDocument()
    })

    it.each(['2026-12-20T11:00', '2026-02-31T09:00', '2026-12-21T09:15:00', '2026-12-21T25:00', 'soon'])(
      'opens on Now for at=%s',
      async (at) => {
        const { s, user } = setupAt(at)
        const dialog = await openDialog(user)

        await waitFor(() => {
          expect(within(dialog).getByRole('radio', { name: 'Now' })).toBeChecked()
        })
        expect(within(dialog).queryByLabelText('Date')).toBeNull()
        await waitFor(() => {
          expect(s.calls.validates.length).toBeGreaterThan(0)
        })
        expect(s.calls.validates.at(-1)?.body).not.toHaveProperty('at')
      },
    )

    it('schedules from the slot after the confirmation tick', async () => {
      const { s, user } = setupAt('2026-12-21T09:15')
      const dialog = await openDialog(user)
      await waitFor(() => {
        expect(within(dialog).getByRole('radio', { name: 'Later' })).toBeChecked()
      })
      await ready(dialog)
      await user.click(within(dialog).getByRole('checkbox', { name: /publishes for real/ }))
      await waitFor(() => {
        expect(within(dialog).getByRole('button', { name: 'Schedule it' })).toBeEnabled()
      })
      await user.click(within(dialog).getByRole('button', { name: 'Schedule it' }))
      await waitFor(() => {
        expect(s.calls.publishes).toHaveLength(1)
      })
      expect(s.calls.publishes[0]?.body).toMatchObject({
        targets: ['a1'],
        dry_run: false,
        confirm: true,
        at: { local: '2026-12-21T09:15:00', zone: 'Asia/Tokyo' },
      })
    })

    it('waits for preferences before the first check, so the slot time is checked at once', async () => {
      let release!: () => void
      const gate = new Promise<void>((resolve) => {
        release = resolve
      })
      const clock = createTestClock(NOW)
      const { s, user } = setup(
        { timezone: 'Asia/Tokyo', preferencesGate: gate },
        { route: '/compose/p1?at=2026-12-21T09:15', clock },
      )
      const dialog = await openDialog(user)
      expect(s.calls.validates).toHaveLength(0)
      release()
      await waitFor(() => {
        expect(within(dialog).getByRole('radio', { name: 'Later' })).toBeChecked()
      })
      await waitFor(() => {
        expect(s.calls.validates).toHaveLength(1)
      })
      expect(s.calls.validates[0]?.body).toMatchObject({
        at: { local: '2026-12-21T09:15:00', zone: 'Asia/Tokyo' },
      })
    })

    it('keeps the slot time when the first save of a new post changes the address', async () => {
      const { s, user, router } = setup(
        { timezone: 'Asia/Tokyo' },
        { route: '/compose/new?at=2026-12-21T09:15', clock: createTestClock(NOW) },
      )
      await user.click(await screen.findByRole('checkbox', { name: 'Shop' }))
      await user.click(await screen.findByRole('button', { name: 'Save and publish' }))
      const dialog = await screen.findByRole('dialog', { name: 'Publish this post' })

      await waitFor(() => {
        expect(router.state.location.pathname).toBe('/compose/p-new')
      })
      expect(router.state.location.search).toBe('?at=2026-12-21T09:15')
      expect(s.calls.creates).toHaveLength(1)
      await waitFor(() => {
        expect(within(dialog).getByRole('radio', { name: 'Later' })).toBeChecked()
      })
      expect(within(dialog).getByLabelText('Date')).toHaveValue('2026-12-21')
      expect(within(dialog).getByLabelText('Time')).toHaveValue('09:15')
    })
  })
})
