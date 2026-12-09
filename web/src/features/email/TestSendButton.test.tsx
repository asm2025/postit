import { act, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { delay, http, HttpResponse } from 'msw'
import { createTestClock } from '@/test/clock'
import { API } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { documentFixture } from './emailServer'
import { TestSendButton } from './TestSendButton'

interface Fault {
  status: number
  code: string
  detail?: string
  retryAfter?: number
  violations?: { code: string; path?: string }[]
}

function setup(answer: Fault | 'ok' = 'ok', render: Parameters<typeof renderApp>[1] = {}) {
  const calls: { account: string; body: unknown }[] = []
  server.use(
    http.post(`${API}/api/v1/accounts/:id/test-email`, async ({ request, params }) => {
      calls.push({ account: String(params.id), body: await request.json() })
      if (answer === 'ok') return new HttpResponse(null, { status: 204 })
      const headers: Record<string, string> = { 'Content-Type': 'application/problem+json' }
      if (answer.retryAfter !== undefined) headers['Retry-After'] = String(answer.retryAfter)
      return HttpResponse.json(
        { code: answer.code, status: answer.status, detail: answer.detail, violations: answer.violations },
        { status: answer.status, headers },
      )
    }),
  )
  const user = userEvent.setup()
  renderApp(<TestSendButton account="a3" doc={documentFixture()} />, render)
  return { calls, user }
}

const send = () => screen.findByRole('button', { name: 'Send a test to me' })

describe('TestSendButton', () => {
  it('sends the document to the signed-in address', async () => {
    const { calls, user } = setup()

    await user.click(await send())

    expect(
      await screen.findByText('Sent to your address. Check your inbox (in development, Papercut).'),
    ).toBeInTheDocument()
    expect(calls).toEqual([{ account: 'a3', body: { email: documentFixture() } }])
  })

  const errors: [string, Fault, string | RegExp][] = [
    [
      'email_address_missing',
      { status: 409, code: 'email_address_missing' },
      'Verify your email address in your profile first.',
    ],
    [
      'live_publish_disabled',
      { status: 409, code: 'live_publish_disabled' },
      'Live sending is off for this deployment.',
    ],
    [
      'test_send_refused',
      { status: 409, code: 'test_send_refused', detail: 'recipient_refused' },
      /didn't take the test email.*recipient_refused/,
    ],
    ['platform_disabled', { status: 409, code: 'platform_disabled' }, 'An admin has switched this platform off.'],
    [
      'platform_unavailable',
      { status: 503, code: 'platform_unavailable' },
      "This platform isn't available right now. Try again later.",
    ],
    [
      'request_timeout',
      { status: 408, code: 'request_timeout' },
      'The mail server took too long. Try again in a moment.',
    ],
    [
      'credentials_invalid',
      { status: 422, code: 'credentials_invalid' },
      "The mail server refused this account's sign-in. Check the account's settings.",
    ],
  ]

  it.each(errors)('test send shows %s', async (_name, fault, message) => {
    const { user } = setup(fault)

    await user.click(await send())

    expect(await screen.findByRole('alert')).toHaveTextContent(message)
    // The button is back for another try.
    expect(await send()).toBeEnabled()
  })

  it('credentials_invalid links to the account', async () => {
    const { user } = setup({ status: 422, code: 'credentials_invalid' })

    await user.click(await send())

    expect(await screen.findByRole('link', { name: 'Open the account' })).toHaveAttribute('href', '/accounts/a3')
  })

  it('validation_failed lists the violations', async () => {
    const { user } = setup({
      status: 422,
      code: 'validation_failed',
      violations: [{ code: 'email_merge_tag_invalid', path: 'email.blocks[1].text' }],
    })

    await user.click(await send())

    expect(await screen.findByRole('group', { name: 'Problems to fix' })).toHaveTextContent(/merge tag/)
  })

  it('a 429 shows the wait', async () => {
    const { user } = setup({ status: 429, code: 'rate_limited', retryAfter: 42 })

    await user.click(await send())

    expect(await screen.findByRole('alert')).toHaveTextContent('Too many tries. Try again in 42 s.')
  })

  it('a 429 without Retry-After shows the general message, not an invented wait', async () => {
    const { user } = setup({ status: 429, code: 'rate_limited' })

    await user.click(await send())

    const alert = await screen.findByRole('alert')
    expect(alert).toHaveTextContent('Too many requests. Wait a moment and try again.')
    expect(alert).not.toHaveTextContent('60 s')
  })

  it('test send cannot be pressed twice while it runs', async () => {
    let release: () => void = () => undefined
    const gate = new Promise<void>((resolve) => {
      release = resolve
    })
    let count = 0
    server.use(
      http.post(`${API}/api/v1/accounts/:id/test-email`, async () => {
        count += 1
        await gate
        await delay(0)
        return new HttpResponse(null, { status: 204 })
      }),
    )
    const user = userEvent.setup()
    renderApp(<TestSendButton account="a3" doc={documentFixture()} />, { clock: createTestClock(0) })

    const button = await send()
    await user.click(button)
    await waitFor(() => {
      expect(screen.getByRole('button', { name: 'Sending a test…' })).toBeDisabled()
    })
    await user.click(screen.getByRole('button', { name: 'Sending a test…' }))
    expect(count).toBe(1)

    act(() => {
      release()
    })
    expect(await screen.findByText(/^Sent to your address/)).toBeInTheDocument()
    expect(count).toBe(1)
  })

  it('test send is owner only', async () => {
    setup('ok', { actAs: 'owner-2' })

    // Wait for the delegated workspace to load, then check the button is not offered.
    await waitFor(() => {
      expect(screen.queryByRole('button', { name: 'Send a test to me' })).not.toBeInTheDocument()
    })
    expect(screen.queryByRole('button')).not.toBeInTheDocument()
  })
})
