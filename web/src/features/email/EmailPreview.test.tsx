import { act, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { useState } from 'react'
import { createTestClock } from '@/test/clock'
import { delay, http, HttpResponse } from 'msw'
import email from '@/i18n/en-US/email.json'
import { API } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import type { EmailBlock, EmailDocument } from './blocks'
import { documentFixture, mockEmailPreview } from './emailServer'
import { EmailPreview } from './EmailPreview'
import { PREVIEW_DELAY_MS } from './queries'

const START = Date.parse('2030-01-01T00:00:00Z')

interface HarnessProps {
  doc?: EmailDocument
  options?: Record<string, unknown>
  leftOut?: number
}

/** The preview with a document the tests change from a button, as typing would. */
function Harness({ doc = documentFixture(), options = {}, leftOut = 0 }: HarnessProps) {
  const [subject, setSubject] = useState(doc.subject)
  const [n, setN] = useState(0)
  return (
    <div>
      <button
        onClick={() => {
          setN((v) => v + 1)
          setSubject(`${doc.subject} ${String(n + 1)}`)
        }}
      >
        edit
      </button>
      <EmailPreview account="a3" doc={{ ...doc, subject }} options={options} leftOut={leftOut} />
    </div>
  )
}

function setup(props: HarnessProps = {}) {
  const clock = createTestClock(START)
  const preview = mockEmailPreview()
  const user = userEvent.setup()
  renderApp(<Harness {...props} />, { clock })
  return { clock, preview, user }
}

const settle = async (clock: ReturnType<typeof createTestClock>, ms: number) => {
  await waitFor(() => {
    expect(clock.pending()).toBeGreaterThan(0)
  })
  act(() => {
    clock.advance(ms)
  })
}

const frame = () => screen.findByTitle<HTMLIFrameElement>('Email preview')

describe('EmailPreview', () => {
  it('preview renders in a sandboxed iframe with srcdoc', async () => {
    setup()

    const iframe = await frame()
    await waitFor(() => {
      expect(iframe).toHaveAttribute('srcdoc', '<p>Spring sale</p>')
    })
    expect(iframe).toHaveAttribute('sandbox', '')
    expect(iframe).toHaveAttribute('referrerpolicy', 'no-referrer')
    expect(screen.getByText('Spring sale', { selector: '[data-inbox-subject]' })).toBeInTheDocument()
    expect(screen.getByText('Links do not open in the preview; send a test to try them.')).toBeInTheDocument()
  })

  it('the iframe never gets allow-scripts', async () => {
    setup()

    const iframe = await frame()
    const sandbox = iframe.getAttribute('sandbox')
    expect(sandbox).toBe('')
    expect(sandbox).not.toContain('allow-scripts')
    expect(sandbox).not.toContain('allow-same-origin')
  })

  it('shows the subject and preheader as an inbox line', async () => {
    setup({ doc: documentFixture({ preheader: 'Only today' }) })

    expect(await screen.findByText('Only today', { selector: '[data-inbox-preheader]' })).toBeInTheDocument()
  })

  it("the inbox line shows the server's preheader, with its sample merge values", async () => {
    const { preview } = setup({ doc: documentFixture({ preheader: 'Hi {{first_name}}' }) })
    preview.state.answer = (call) => ({
      subject: call.body.email.subject,
      html: '<p>x</p>',
      text: 'x',
      preheader: 'Hi Alex',
      violations: [],
    })

    expect(await screen.findByText('Hi Alex', { selector: '[data-inbox-preheader]' })).toBeInTheDocument()
    expect(screen.queryByText('Hi {{first_name}}')).toBeNull()
  })

  it('width switch changes the frame width', async () => {
    const { user } = setup()

    const iframe = await frame()
    expect(iframe).toHaveAttribute('data-width', '600')
    await user.click(screen.getByRole('radio', { name: 'Phone' }))
    expect(iframe).toHaveAttribute('data-width', '375')
    await user.click(screen.getByRole('radio', { name: 'Desktop' }))
    expect(iframe).toHaveAttribute('data-width', '600')
  })

  it('preview waits for typing to stop and drops stale answers', async () => {
    const { clock, preview, user } = setup()
    await waitFor(() => {
      expect(preview.calls).toHaveLength(1)
    })

    await user.click(screen.getByRole('button', { name: 'edit' }))
    await settle(clock, PREVIEW_DELAY_MS - 1)
    expect(preview.calls).toHaveLength(1)
    // Another change restarts the wait.
    await user.click(screen.getByRole('button', { name: 'edit' }))
    await settle(clock, PREVIEW_DELAY_MS - 1)
    expect(preview.calls).toHaveLength(1)
    await settle(clock, 1)

    await waitFor(() => {
      expect(preview.calls).toHaveLength(2)
    })
    expect(preview.calls[1].body.email.subject).toBe('Spring sale 2')
    await waitFor(() => {
      expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>Spring sale 2</p>')
    })
  })

  it('a 429 keeps the last preview and pauses until Retry-After', async () => {
    const { clock, preview, user } = setup()
    await waitFor(() => {
      expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>Spring sale</p>')
    })

    preview.faults.push({ status: 429, code: 'rate_limited', retryAfter: 30 })
    await user.click(screen.getByRole('button', { name: 'edit' }))
    await settle(clock, PREVIEW_DELAY_MS)
    expect(await screen.findByText('Preview paused for 30 s')).toBeInTheDocument()
    expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>Spring sale</p>')
    expect(preview.calls).toHaveLength(2)

    // A change during the pause sends nothing.
    await user.click(screen.getByRole('button', { name: 'edit' }))
    await settle(clock, PREVIEW_DELAY_MS)
    expect(preview.calls).toHaveLength(2)

    await settle(clock, 30_000)
    await waitFor(() => {
      expect(preview.calls).toHaveLength(3)
    })
    expect(preview.calls[2].body.email.subject).toBe('Spring sale 2')
    await waitFor(() => {
      expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>Spring sale 2</p>')
    })
    expect(screen.queryByText(/Preview paused/)).not.toBeInTheDocument()
  })

  it('no timer runs while the preview is not paused', async () => {
    const { clock } = setup()

    await waitFor(() => {
      expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>Spring sale</p>')
    })
    // Nothing ticks once the preview is shown, so nothing renders it again every second.
    expect(clock.pending()).toBe(0)
  })

  it('plain text tab', async () => {
    const { user } = setup()
    await waitFor(() => {
      expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>Spring sale</p>')
    })

    await user.click(screen.getByRole('tab', { name: 'Plain text' }))

    const text = await screen.findByText('Text of Spring sale')
    expect(text.tagName).toBe('PRE')
  })

  it('a document with violations still previews and lists them', async () => {
    const clock = createTestClock(START)
    const preview = mockEmailPreview()
    preview.state.answer = () => ({
      subject: '',
      html: '<p>draft</p>',
      text: '',
      violations: [{ code: 'option_required', path: 'options.lists' } as never],
    })
    renderApp(<Harness />, { clock })

    await waitFor(() => {
      expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>draft</p>')
    })
    const list = await screen.findByRole('group', { name: 'Problems to fix' })
    expect(list).toBeInTheDocument()
  })

  it('a 422 keeps the last preview dimmed with its violations', async () => {
    const { clock, preview, user } = setup()
    await waitFor(() => {
      expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>Spring sale</p>')
    })

    preview.faults.push({
      status: 422,
      code: 'validation_failed',
      violations: [{ code: 'email_merge_tag_invalid', path: 'email.blocks[1].text' }],
    })
    await user.click(screen.getByRole('button', { name: 'edit' }))
    await settle(clock, PREVIEW_DELAY_MS)

    const group = await screen.findByRole('group', { name: 'Problems to fix' })
    expect(group).toBeInTheDocument()
    const iframe = screen.getByTitle('Email preview')
    expect(iframe).toHaveAttribute('srcdoc', '<p>Spring sale</p>')
    expect(iframe.closest('[data-dimmed]')).not.toBeNull()
  })

  it('the preview sends the target options', async () => {
    const { preview } = setup({ options: { lists: ['l1'], tags: ['vip'] } })

    await waitFor(() => {
      expect(preview.calls).toHaveLength(1)
    })
    expect(preview.calls[0].account).toBe('a3')
    expect(preview.calls[0].body.options).toEqual({ lists: ['l1'], tags: ['vip'] })
    expect(preview.calls[0].body.email.subject).toBe('Spring sale')
  })

  it('left-out blocks are counted', async () => {
    setup({ leftOut: 2 })

    expect(await screen.findByText('2 unfinished blocks are not in this preview.')).toBeInTheDocument()
  })

  it('one left-out block is counted in the singular', async () => {
    setup({ leftOut: 1 })

    expect(await screen.findByText('1 unfinished block is not in this preview.')).toBeInTheDocument()
  })

  it('an image in raw HTML shows the CSP hint', async () => {
    const blocks: EmailBlock[] = [{ type: 'html', html: '<p>Hi</p><img src="https://cdn.example.com/a.png" alt="a">' }]
    setup({ doc: documentFixture({ blocks }) })

    expect(
      await screen.findByText('Images from other sites show in the sent email but not in this preview.'),
    ).toBeInTheDocument()
  })

  it('image blocks alone show no hint', async () => {
    const blocks: EmailBlock[] = [
      { type: 'image', asset: 'm1', alt: 'A cat', link: null },
      { type: 'html', html: '<p>No pictures here</p>' },
    ]
    setup({ doc: documentFixture({ blocks }) })

    await frame()
    expect(screen.queryByText(/Images from other sites/)).not.toBeInTheDocument()
  })

  it('desktop is not capped below 600 px, and the frame scrolls instead', async () => {
    setup()

    const iframe = await frame()
    expect(iframe.className).not.toMatch(/max-w-full/)
    expect(iframe.className).toContain('[inline-size:600px]')
    expect(iframe.parentElement?.className).toMatch(/overflow-x-auto/)
  })

  it('a 422 without violations shows an error, not a fix-the-problems line', async () => {
    const { clock, preview, user } = setup()
    await waitFor(() => {
      expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>Spring sale</p>')
    })

    preview.faults.push({ status: 422, code: 'validation_failed' })
    await user.click(screen.getByRole('button', { name: 'edit' }))
    await settle(clock, PREVIEW_DELAY_MS)

    expect(await screen.findByRole('alert')).toHaveTextContent('The request was not valid.')
    expect(screen.getByText(email.preview.unavailable)).toBeInTheDocument()
    expect(screen.queryByText(email.preview.disconnected)).not.toBeInTheDocument()
    expect(screen.queryByText(/Fix the problems below/)).not.toBeInTheDocument()
    expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>Spring sale</p>')
  })

  it('a disconnected account says so, not the generic hint', async () => {
    const { clock, preview, user } = setup()
    await waitFor(() => {
      expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>Spring sale</p>')
    })

    preview.faults.push({ status: 422, code: 'validation_failed', reason: 'account_disconnected' })
    await user.click(screen.getByRole('button', { name: 'edit' }))
    await settle(clock, PREVIEW_DELAY_MS)

    expect(await screen.findByText(email.preview.disconnected)).toBeInTheDocument()
    expect(screen.queryByText(email.preview.unavailable)).not.toBeInTheDocument()
  })

  it.each([
    ['an http image', '<img src="http://cdn.example.com/a.png">'],
    ['a data image', '<img src="data:image/png;base64,AAAA">'],
  ])('%s shows no hint', async (_name, html) => {
    setup({ doc: documentFixture({ blocks: [{ type: 'html', html }] }) })

    await frame()
    expect(screen.queryByText(/Images from other sites/)).not.toBeInTheDocument()
  })

  it('an https image on an uppercase scheme from another site shows the hint', async () => {
    setup({ doc: documentFixture({ blocks: [{ type: 'html', html: '<img src="HTTPS://cdn.example.com/a.png">' }] }) })

    expect(await screen.findByText(/Images from other sites/)).toBeInTheDocument()
  })
})

describe.each(['ltr', 'rtl'] as const)('EmailPreview (%s)', (dir) => {
  beforeEach(() => {
    document.documentElement.dir = dir
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
  })

  it('renders the frame, the width switch, and the hint', async () => {
    setup({ doc: documentFixture({ blocks: [{ type: 'html', html: '<img src="https://cdn.example.com/a.png">' }] }) })

    const iframe = await frame()
    expect(document.documentElement.dir).toBe(dir)
    expect(iframe).toHaveAttribute('sandbox', '')
    expect(iframe.className).toMatch(/mx-auto/)
    expect(iframe.className).not.toMatch(/(^|\s)(left|right|ml|mr|pl|pr)-/)
    const section = iframe.closest('section')!
    expect(within(section).getByRole('radio', { name: 'Desktop' })).toBeInTheDocument()
    expect(within(section).getByRole('radio', { name: 'Phone' })).toBeInTheDocument()
    expect(within(section).getByText('Links do not open in the preview; send a test to try them.')).toBeInTheDocument()
    expect(within(section).getByText(/Images from other sites/)).toBeInTheDocument()
  })
})

describe('stale answers', () => {
  it('an older answer that lands last never replaces the newer one', async () => {
    const clock = createTestClock(START)
    let releaseFirst: () => void = () => undefined
    const gate = new Promise<void>((resolve) => {
      releaseFirst = resolve
    })
    const subjects: string[] = []
    server.use(
      http.post(`${API}/api/v1/accounts/:id/email-preview`, async ({ request }) => {
        const body = (await request.json()) as { email: EmailDocument }
        subjects.push(body.email.subject)
        if (subjects.length === 1) await gate
        await delay(0)
        return HttpResponse.json({
          subject: body.email.subject,
          html: `<p>${body.email.subject}</p>`,
          text: '',
          violations: [],
        })
      }),
    )
    const user = userEvent.setup()
    renderApp(<Harness />, { clock })
    await waitFor(() => {
      expect(subjects).toHaveLength(1)
    })

    await user.click(screen.getByRole('button', { name: 'edit' }))
    await settle(clock, PREVIEW_DELAY_MS)
    await waitFor(() => {
      expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>Spring sale 1</p>')
    })

    act(() => {
      releaseFirst()
    })
    await delay(30)
    expect(screen.getByTitle('Email preview')).toHaveAttribute('srcdoc', '<p>Spring sale 1</p>')
  })
})
