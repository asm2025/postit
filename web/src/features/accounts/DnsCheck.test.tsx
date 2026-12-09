import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { Route, Routes } from 'react-router'
import { vi } from 'vitest'
import { API, delegatedWorkspaceFixture, meFixture, ownWorkspaceFixture, platformFixture } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { AccountDetailPage } from './AccountDetailPage'
import type { Account } from './queries'

const OWNER = '0000000a-0000-7000-8000-00000000000a'
const ID = '018f0000-0000-7000-8000-0000000000a1'

const account: Account = {
  id: ID,
  platform: 'mail',
  display_name: 'Newsletter',
  remote_account_id: 'news@example.com',
  status: 'active',
  test_account: false,
  last_checked_at: '2026-11-20T10:00:00Z',
  created_at: '2026-10-01T10:00:00Z',
  updated_at: '2026-10-01T10:00:00Z',
}

interface Finding {
  code: string
  record: 'spf' | 'dkim' | 'dmarc'
  status: 'ok' | 'missing' | 'weak' | 'unknown'
}

const findings = (dkim: Finding): { findings: Finding[] } => ({
  findings: [
    { code: 'spf_weak', record: 'spf', status: 'weak' },
    dkim,
    { code: 'dmarc_missing', record: 'dmarc', status: 'missing' },
  ],
})

function mock(capabilities: string[] = ['sender_domain_check']) {
  const check = vi.fn()
  server.use(
    http.get(`${API}/api/v1/me`, () => HttpResponse.json(meFixture())),
    http.get(`${API}/api/v1/platforms`, () =>
      HttpResponse.json([platformFixture('mail', 'Email', { capabilities, kind: 'direct' } as never)]),
    ),
    http.get(`${API}/api/v1/platforms/:id/icon`, () => new Promise(() => undefined)),
    http.get(`${API}/api/v1/accounts/:id`, () => HttpResponse.json(account)),
    http.get(`${API}/api/v1/accounts/:id/writing-style`, () =>
      HttpResponse.json({
        account_id: ID,
        id: null,
        tone: '',
        emoji: 'light',
        hashtags: 'few',
        language: null,
        notes: '',
        updated_at: null,
      }),
    ),
  )
  return check
}

const page = () => (
  <Routes>
    <Route path="/accounts/:id" element={<AccountDetailPage />} />
  </Routes>
)

const delegated = {
  actAs: OWNER,
  workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER, { level: 'publish' })],
}

it('shows three findings with guidance', async () => {
  const check = mock()
  server.use(
    http.get(`${API}/api/v1/accounts/:id/dns-check`, ({ request }) => {
      check(new URL(request.url).searchParams.get('dkim_selector'))
      return HttpResponse.json(findings({ code: 'dkim_ok', record: 'dkim', status: 'ok' }))
    }),
  )
  const user = userEvent.setup()
  renderApp(null, { routes: page(), route: `/accounts/${ID}` })
  await user.click(await screen.findByRole('button', { name: 'Check my domain' }))
  const rows = await screen.findAllByRole('listitem')
  const spf = rows.find((r) => within(r).queryByText('SPF'))!
  expect(within(spf).getByText('Needs attention')).toBeInTheDocument()
  expect(within(spf).getByText(/receiving mail servers/i)).toBeInTheDocument()
  const dkim = rows.find((r) => within(r).queryByText('DKIM'))!
  expect(within(dkim).getByText('Looks good')).toBeInTheDocument()
  const dmarc = rows.find((r) => within(r).queryByText('DMARC'))!
  expect(within(dmarc).getByText('Missing')).toBeInTheDocument()
  expect(check).toHaveBeenCalledWith(null)
})

it('dkim unknown wording depends on the selector', async () => {
  mock()
  server.use(
    http.get(`${API}/api/v1/accounts/:id/dns-check`, () =>
      HttpResponse.json(findings({ code: 'dkim_unknown', record: 'dkim', status: 'unknown' })),
    ),
  )
  const user = userEvent.setup()
  renderApp(null, { routes: page(), route: `/accounts/${ID}` })
  await user.click(await screen.findByRole('button', { name: 'Check my domain' }))
  expect(await screen.findByText(/Enter the selector/)).toBeInTheDocument()
  await user.type(screen.getByLabelText('DKIM selector (optional)'), 's1')
  await user.click(screen.getByRole('button', { name: 'Check my domain' }))
  expect(await screen.findByText(/couldn't be looked up/)).toBeInTheDocument()
  expect(screen.queryByText(/Enter the selector/)).not.toBeInTheDocument()
})

it('bad selector marks the field', async () => {
  mock()
  server.use(
    http.get(`${API}/api/v1/accounts/:id/dns-check`, () =>
      HttpResponse.json(
        { code: 'validation_failed', status: 422, title: 'Invalid', field: 'dkim_selector' },
        { status: 422 },
      ),
    ),
  )
  const user = userEvent.setup()
  renderApp(null, { routes: page(), route: `/accounts/${ID}` })
  await user.type(await screen.findByLabelText('DKIM selector (optional)'), 'bad selector')
  await user.click(screen.getByRole('button', { name: 'Check my domain' }))
  await waitFor(() => {
    expect(screen.getByLabelText('DKIM selector (optional)')).toBeInvalid()
  })
  expect(screen.getByText(/one word/)).toBeInTheDocument()
})

it('shows the wait when rate limited', async () => {
  mock()
  server.use(
    http.get(`${API}/api/v1/accounts/:id/dns-check`, () =>
      HttpResponse.json(
        { code: 'rate_limited', status: 429, title: 'Slow down' },
        { status: 429, headers: { 'Retry-After': '30' } },
      ),
    ),
  )
  const user = userEvent.setup()
  renderApp(null, { routes: page(), route: `/accounts/${ID}` })
  await user.click(await screen.findByRole('button', { name: 'Check my domain' }))
  expect(await screen.findByText(/Try again in 30 seconds/)).toBeInTheDocument()
})

it('only the owner sees the check', async () => {
  mock()
  renderApp(null, { routes: page(), route: `/accounts/${ID}`, ...delegated })
  expect(await screen.findByRole('heading', { name: 'Newsletter', level: 1 })).toBeInTheDocument()
  await screen.findByLabelText('Tone')
  expect(screen.queryByRole('button', { name: 'Check my domain' })).not.toBeInTheDocument()
})

it('hidden for accounts without the capability', async () => {
  mock([])
  renderApp(null, { routes: page(), route: `/accounts/${ID}` })
  expect(await screen.findByRole('heading', { name: 'Newsletter', level: 1 })).toBeInTheDocument()
  await screen.findByLabelText('Tone')
  expect(screen.queryByRole('button', { name: 'Check my domain' })).not.toBeInTheDocument()
})

describe('rtl render', () => {
  beforeEach(() => {
    document.documentElement.dir = 'rtl'
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
  })

  it('keeps the selector input left to right and shows the rows', async () => {
    mock()
    server.use(
      http.get(`${API}/api/v1/accounts/:id/dns-check`, () =>
        HttpResponse.json(findings({ code: 'dkim_ok', record: 'dkim', status: 'ok' })),
      ),
    )
    const user = userEvent.setup()
    renderApp(null, { routes: page(), route: `/accounts/${ID}` })
    expect(await screen.findByLabelText('DKIM selector (optional)')).toHaveAttribute('dir', 'ltr')
    await user.click(screen.getByRole('button', { name: 'Check my domain' }))
    expect(await screen.findAllByRole('listitem')).toHaveLength(3)
  })
})
