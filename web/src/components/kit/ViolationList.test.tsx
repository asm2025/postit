import { screen, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { vi } from 'vitest'
import { accountFixture, API, platformFixture } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { ViolationList, type Violation } from './ViolationList'

const accounts = [
  accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' }),
  accountFixture({ id: 'a2', display_name: 'Café', platform: 'p2' }),
]

beforeEach(() => {
  server.use(
    http.get(`${API}/api/v1/platforms`, () =>
      HttpResponse.json([platformFixture('p1', 'Chirper'), platformFixture('p2', 'Pixelfed')]),
    ),
  )
})

const tooLong: Violation = { code: 'text_too_long', path: 'text', params: { actual: 301, max: 280 } as never }

describe.each(['ltr', 'rtl'] as const)('ViolationList (%s)', (dir) => {
  beforeEach(() => {
    document.documentElement.dir = dir
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
  })

  it('groups by target with the platform badge', async () => {
    renderApp(
      <ViolationList
        violations={[{ code: 'schedule_in_past' }]}
        targets={[
          { account_id: 'a1', violations: [tooLong] },
          { account_id: 'a2', violations: [] },
        ]}
        accounts={accounts}
      />,
    )

    const group = await screen.findByRole('heading', { name: /Shop/ })
    expect(group).toBeInTheDocument()
    expect(screen.queryByRole('heading', { name: /Café/ })).toBeNull() // no problems, no group
    expect(screen.getByText("Pick a time that hasn't passed yet.")).toBeInTheDocument()
    // The badge names the platform for screen readers.
    expect(await within(group).findByText('Chirper')).toBeInTheDocument()
  })

  it('fills the message from the params and names the field', async () => {
    renderApp(<ViolationList violations={[tooLong]} accounts={accounts} />)

    expect(await screen.findByText('The text is 301 characters; this platform allows 280.')).toBeInTheDocument()
    expect(screen.getByText('Text:')).toBeInTheDocument()
  })

  it('measures a byte limit in bytes', async () => {
    const tooLongBytes: Violation = {
      code: 'text_too_long',
      path: 'text',
      params: { actual: 3001, max: 3000, measure: 'bytes' } as never,
    }
    renderApp(<ViolationList violations={[tooLongBytes]} accounts={accounts} />)

    expect(await screen.findByText('The text is 3001 bytes; this platform allows 3000 bytes.')).toBeInTheDocument()
  })

  it('labels a file and an option by what they are', async () => {
    renderApp(
      <ViolationList
        violations={[
          { code: 'media_not_ready', path: 'media[1]' },
          { code: 'option_required', path: 'options.board' },
        ]}
        accounts={accounts}
      />,
    )

    expect(await screen.findByText('File 2:')).toBeInTheDocument()
    expect(screen.getByText('Option board:')).toBeInTheDocument()
  })

  it('shorten_text and remove_media fixes are buttons', async () => {
    const onFix = vi.fn()
    const user = userEvent.setup()
    const shorten: Violation = { ...tooLong, fix: { type: 'shorten_text', max: 280 } }
    const remove: Violation = { code: 'media_count', path: 'media', fix: { type: 'remove_media', index: 2 } }
    renderApp(
      <ViolationList
        violations={[]}
        targets={[{ account_id: 'a1', violations: [shorten, remove] }]}
        accounts={accounts}
        onFix={onFix}
      />,
    )

    await user.click(await screen.findByRole('button', { name: 'Shorten the text to 280' }))
    expect(onFix).toHaveBeenLastCalledWith('a1', shorten)
    await user.click(screen.getByRole('button', { name: 'Remove this file' }))
    expect(onFix).toHaveBeenLastCalledWith('a1', remove)
  })

  it('a fix on the shared post reports no target', async () => {
    const onFix = vi.fn()
    const user = userEvent.setup()
    const remove: Violation = { code: 'media_count', fix: { type: 'remove_media' } }
    renderApp(<ViolationList violations={[remove]} accounts={accounts} onFix={onFix} />)

    await user.click(await screen.findByRole('button', { name: 'Remove all files' }))
    expect(onFix).toHaveBeenCalledWith(null, remove)
  })

  it('fit and trim are hints only', async () => {
    const fit: Violation = { code: 'media_aspect_ratio', fix: { type: 'fit', aspect: '1:1' } }
    const trim: Violation = { code: 'media_duration', fix: { type: 'trim', max_ms: 60_000 } }
    renderApp(<ViolationList violations={[fit, trim]} accounts={accounts} onFix={() => undefined} />)

    expect(await screen.findByText('Needs a 1:1 crop')).toBeInTheDocument()
    expect(screen.getByText('Needs a video of 60 seconds or less')).toBeInTheDocument()
    expect(screen.queryByRole('button')).toBeNull()
  })

  it('an agent_rule shows the agent text', async () => {
    renderApp(
      <ViolationList
        violations={[
          { code: 'agent_rule', params: { message: { key: 'nope.unknown', en: 'Use fewer tags.' } } as never },
        ]}
        accounts={accounts}
      />,
    )

    expect(await screen.findByText('Use fewer tags.')).toBeInTheDocument()
  })
})
