import { readFileSync } from 'node:fs'
import path from 'node:path'
import { act, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { vi } from 'vitest'
import common from '@/i18n/en-US/common.json'
import contacts from '@/i18n/en-US/contacts.json'
import { createTestClock } from '@/test/clock'
import { API, delegatedWorkspaceFixture, ownWorkspaceFixture } from '@/test/fixtures'
import { renderRouted } from '@/test/render'
import { server } from '@/test/server'
import { RequireOwn } from '@/workspace/RequireOwn'
import { importFixture, listFixture, mockContactImport, mockContacts, problem } from '../contactsServer'
import { ImportContactsPage } from './ImportContactsPage'

const routes = [{ element: <RequireOwn />, children: [{ path: '/contacts/import', element: <ImportContactsPage /> }] }]
const route = '/contacts/import'
const ATTEST = 'Everyone in this file agreed to get email from me, and the consent column says where.'

const csv = (text = 'email,consent source,first name\nada@example.com,web form,Ada\nbob@example.com,web form,Bob\n') =>
  new File([text], 'people.csv', { type: 'text/csv' })

async function pick(user: ReturnType<typeof userEvent.setup>, file = csv()) {
  await user.upload(await screen.findByLabelText('CSV file'), file)
  await screen.findByRole('table', { name: 'Preview' })
}

const start = () => screen.getByRole('button', { name: /^Start/ })

afterEach(() => {
  vi.restoreAllMocks()
})

describe('ImportContactsPage', () => {
  it('start is disabled until email and consent are mapped and the attestation is ticked', async () => {
    mockContacts({ lists: [listFixture()] })
    mockContactImport()
    const user = userEvent.setup()
    renderRouted(routes, { route })
    expect(await screen.findByRole('button', { name: /^Start/ })).toBeDisabled()

    // No consent column in this file: the guess maps the email only.
    await pick(user, csv('email,name\nada@example.com,Ada\n'))
    expect(screen.getByRole('combobox', { name: /^Email/ })).toHaveTextContent('email')
    await user.click(screen.getByRole('checkbox', { name: ATTEST }))
    expect(start()).toBeDisabled()

    await user.click(screen.getByRole('combobox', { name: /^Where they agreed/ }))
    await user.click(await screen.findByRole('option', { name: 'name' }))
    expect(start()).toBeEnabled()

    await user.click(screen.getByRole('checkbox', { name: ATTEST }))
    expect(start()).toBeDisabled()
  })

  it('shows five preview rows, in their own direction, and the header problems', async () => {
    mockContacts({ lists: [] })
    mockContactImport()
    const user = userEvent.setup()
    renderRouted(routes, { route })
    const rows = Array.from({ length: 7 }, (_, i) => `منى${String(i)}@example.com,نموذج`).join('\n')
    await pick(user, csv(`email,consent source,consent source,\n${rows}\n`))

    const table = screen.getByRole('table', { name: 'Preview' })
    expect(within(table).getAllByRole('row')).toHaveLength(6)
    expect(within(table).getByText('منى0@example.com')).toHaveAttribute('dir', 'auto')
    expect(screen.getByText(/appears more than once/)).toHaveTextContent('consent source')
    expect(screen.getByText(/has no name/)).toBeInTheDocument()
    // A mapped column that is also duplicated is ambiguous for the server.
    expect(start()).toBeDisabled()
  })

  it('sends the mapping, the list, and the file as multipart with an Idempotency-Key', async () => {
    mockContacts({ lists: [listFixture({ id: 'l1', name: 'Newsletter' })] })
    const calls = mockContactImport()
    const append = vi.spyOn(FormData.prototype, 'append')
    const user = userEvent.setup()
    renderRouted(routes, { route })
    await pick(user)
    await user.click(screen.getByRole('combobox', { name: 'Add to list' }))
    await user.click(await screen.findByRole('option', { name: 'Newsletter' }))
    await user.click(screen.getByRole('checkbox', { name: ATTEST }))
    await user.click(start())

    await waitFor(() => {
      expect(calls.uploads).toHaveLength(1)
    })
    const sent = calls.uploads[0]
    expect(sent.options).toEqual({
      attest_consent: true,
      list_id: 'l1',
      columns: { email: 'email', consent_source: 'consent source', first_name: 'first name', fields: {} },
    })
    // Options first, then the file itself, under its own name.
    expect(sent.order).toEqual(['options', 'file'])
    expect(sent.hasFile).toBe(true)
    const [, sentFile, sentName] = append.mock.calls.find(([field]) => field === 'file') ?? []
    expect(sentName).toBe('people.csv')
    expect(await (sentFile as File).text()).toContain('ada@example.com,web form,Ada')
    expect(sent.key).toMatch(/^[0-9a-f-]{36}$/)
    expect(sent.contentType).toMatch(/^multipart\/form-data; boundary=/)
  })

  it('a second start sends the same Idempotency-Key, and a changed option a new one', async () => {
    mockContacts({ lists: [] })
    const calls = mockContactImport()
    const user = userEvent.setup()
    renderRouted(routes, { route })
    await pick(user)
    await user.click(screen.getByRole('checkbox', { name: ATTEST }))
    await user.click(start())
    await waitFor(() => {
      expect(calls.uploads).toHaveLength(1)
    })
    await waitFor(() => {
      expect(start()).toBeEnabled()
    })
    await user.click(start())
    await waitFor(() => {
      expect(calls.uploads).toHaveLength(2)
    })
    expect(calls.uploads[1].key).toBe(calls.uploads[0].key)

    // Different options are a different request.
    await user.click(screen.getByRole('combobox', { name: 'Tags' }))
    await user.click(await screen.findByRole('option', { name: 'first name' }))
    await user.click(start())
    await waitFor(() => {
      expect(calls.uploads).toHaveLength(3)
    })
    expect(calls.uploads[2].key).not.toBe(calls.uploads[0].key)
  })

  it('start is disabled while the upload runs', async () => {
    mockContacts({ lists: [] })
    let release: () => void = () => undefined
    const gate = new Promise<void>((resolve) => {
      release = resolve
    })
    mockContactImport()
    let posts = 0
    server.use(
      http.post(`${API}/api/v1/contacts/import`, async () => {
        posts += 1
        await gate
        return HttpResponse.json(importFixture(), { status: 202 })
      }),
    )
    const user = userEvent.setup()
    renderRouted(routes, { route })
    await pick(user)
    await user.click(screen.getByRole('checkbox', { name: ATTEST }))
    await user.click(start())
    await waitFor(() => {
      expect(screen.getByRole('button', { name: 'Uploading…' })).toBeDisabled()
    })
    expect(posts).toBe(1)
    release()
    await waitFor(() => {
      expect(start()).toBeEnabled()
    })
  })

  it('import polls and shows the report', async () => {
    mockContacts({ lists: [] })
    let finished = false
    const calls = mockContactImport({
      start: [() => HttpResponse.json(importFixture({ rows_ok: 1, rows_total: 4 }), { status: 202 })],
      get: () => {
        if (!finished) return importFixture({ rows_ok: 1, rows_total: 4 })
        return importFixture({
          status: 'completed',
          rows_total: 4,
          rows_ok: 2,
          rows_rejected: 2,
          report: {
            entries: [
              { row: 3, code: 'email_invalid' },
              { row: 4, code: 'contact_limit_exceeded' },
            ],
            totals: { email_invalid: 1, contact_limit_exceeded: 1 },
          },
        })
      },
    })
    const clock = createTestClock(Date.parse('2030-03-01T00:00:00Z'))
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route, clock })
    await pick(user)
    // Other parts of the page may hold clock subscriptions of their own; the poll is what comes on top.
    const idle = clock.pending()
    await user.click(screen.getByRole('checkbox', { name: ATTEST }))
    await user.click(start())

    const bar = await screen.findByRole('progressbar', { name: 'Rows processed' })
    expect(bar).toHaveAttribute('aria-valuenow', '1')
    await waitFor(() => {
      expect(clock.pending()).toBeGreaterThan(idle)
    })
    // Nothing is read again until the clock ticks.
    const reads = calls.gets
    await new Promise((resolve) => setTimeout(resolve, 50))
    expect(calls.gets).toBe(reads)
    expect(screen.queryByText('Import finished')).toBeNull()
    finished = true
    act(() => {
      clock.advance(2000)
    })
    expect(await screen.findByText('Import finished')).toBeInTheDocument()
    expect(screen.getByText('2 contacts imported')).toBeInTheDocument()
    expect(screen.getByText('2 rows rejected')).toBeInTheDocument()
    const report = screen.getByRole('table', { name: 'Rejected rows' })
    expect(within(report).getByText('3')).toBeInTheDocument()
    expect(within(report).getByText(contacts.importRejection.email_invalid)).toBeInTheDocument()
    expect(within(report).getByText(contacts.importRejection.contact_limit_exceeded)).toBeInTheDocument()
    // The import ID is the only thing in the URL.
    expect(router.state.location.search).toBe('?import=imp1')
    // Finished: the poll stops.
    await waitFor(() => {
      expect(clock.pending()).toBe(idle)
    })
  })

  it('rows refused for the contacts cap name the cap the report holds', async () => {
    mockContacts({ lists: [] })
    mockContactImport({
      get: () =>
        importFixture({
          status: 'completed',
          rows_total: 2,
          rows_ok: 1,
          rows_rejected: 1,
          report: {
            entries: [{ row: 3, code: 'contact_limit_exceeded' }],
            totals: { contact_limit_exceeded: 1 },
            limit: 1500,
          },
        }),
    })
    renderRouted(routes, { route: `${route}?import=imp1` })

    const report = await screen.findByRole('table', { name: 'Rejected rows' })
    expect(within(report).getByText('Adding this contact would pass your contacts limit of 1,500.')).toBeInTheDocument()
    expect(screen.getByText('Adding this contact would pass your contacts limit of 1,500.: 1')).toBeInTheDocument()
  })

  it('a reloaded page shows the import named in the URL', async () => {
    mockContacts({ lists: [] })
    mockContactImport({ get: () => importFixture({ status: 'completed', rows_ok: 3, rows_total: 3 }) })
    renderRouted(routes, { route: `${route}?import=imp1` })
    expect(await screen.findByText('3 contacts imported')).toBeInTheDocument()
  })

  it('picking a new file leaves the import the URL named', async () => {
    mockContacts({ lists: [] })
    mockContactImport({ get: () => importFixture({ status: 'completed', rows_ok: 3, rows_total: 3 }) })
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: `${route}?import=imp1` })
    expect(await screen.findByText('3 contacts imported')).toBeInTheDocument()

    await pick(user)

    expect(router.state.location.search).toBe('')
    expect(screen.queryByText('3 contacts imported')).toBeNull()
  })

  it('a failed import says so', async () => {
    mockContacts({ lists: [] })
    mockContactImport({ get: () => importFixture({ status: 'failed' }) })
    renderRouted(routes, { route: `${route}?import=imp1` })
    expect(await screen.findByText(contacts.import.failed)).toBeInTheDocument()
  })

  it('every rejection code has a label', () => {
    const spec = JSON.parse(
      readFileSync(path.join(import.meta.dirname, '../../../../../backend/openapi.json'), 'utf8'),
    ) as { components: { schemas: { ContactImportRejectionCode: { enum: string[] } } } }
    const codes = spec.components.schemas.ContactImportRejectionCode.enum
    const labels = contacts.importRejection
    expect(codes.length).toBeGreaterThan(0)
    for (const code of codes) {
      expect(Object.hasOwn(labels, code), `importRejection.${code}`).toBe(true)
      expect(labels[code as keyof typeof labels].trim(), code).not.toBe('')
    }
    for (const key of Object.keys(labels)) expect(codes, key).toContain(key)
  })

  describe('server errors are translated', () => {
    async function failWith(answer: () => Response, extra?: (calls: ReturnType<typeof mockContactImport>) => void) {
      mockContacts({ lists: [] })
      const calls = mockContactImport({ start: [answer] })
      extra?.(calls)
      const user = userEvent.setup()
      const clock = createTestClock(0)
      renderRouted(routes, { route, clock })
      await pick(user)
      await user.click(screen.getByRole('checkbox', { name: ATTEST }))
      await user.click(start())
      return { user, clock, calls }
    }

    it.each([
      [400, 'consent_attestation_required', contacts.import.error.consent_attestation_required],
      [413, 'csv_too_large', contacts.import.error.csv_too_large],
      [408, 'request_timeout', 'The upload stalled. Try again.'],
    ])('%i %s', async (status, code, message) => {
      await failWith(() => problem(status, code))
      expect(await screen.findByRole('alert')).toHaveTextContent(message)
    })

    it('422 csv_invalid with the server detail', async () => {
      await failWith(() => problem(422, 'csv_invalid', { detail: "column 'consent source' is missing" }))
      const alert = await screen.findByRole('alert')
      expect(alert).toHaveTextContent(contacts.import.error.csv_invalid)
      expect(alert).toHaveTextContent("column 'consent source' is missing")
    })

    it('413 payload_too_large shows the size', async () => {
      await failWith(() => problem(413, 'payload_too_large', { max_bytes: 5 * 1024 * 1024 }))
      expect(await screen.findByRole('alert')).toHaveTextContent('5 MB')
    })

    it('409 idempotency_in_progress retries once after two seconds', async () => {
      const { clock, calls } = await failWith(() => problem(409, 'idempotency_in_progress'))
      await waitFor(() => {
        expect(calls.uploads).toHaveLength(1)
      })
      await waitFor(() => {
        expect(clock.pending()).toBeGreaterThan(0)
      })
      expect(screen.queryByRole('alert')).toBeNull()
      act(() => {
        clock.advance(2000)
      })
      await waitFor(() => {
        expect(calls.uploads).toHaveLength(2)
      })
      expect(calls.uploads[1].key).toBe(calls.uploads[0].key)
      // Still running after the retry: the user is told, and nothing loops.
      expect(await screen.findByRole('alert')).toHaveTextContent(contacts.import.error.idempotency_in_progress)
      expect(calls.uploads).toHaveLength(2)
    })

    it('409 idempotency_in_progress stops waiting when the page goes away', async () => {
      mockContacts({ lists: [] })
      const calls = mockContactImport({ start: [() => problem(409, 'idempotency_in_progress')] })
      const clock = createTestClock(0)
      const user = userEvent.setup()
      const { unmount } = renderRouted(routes, { route, clock })
      await pick(user)
      await user.click(screen.getByRole('checkbox', { name: ATTEST }))
      const idle = clock.pending()
      await user.click(start())
      await waitFor(() => {
        expect(clock.pending()).toBeGreaterThan(idle)
      })

      unmount()

      // The wait for the retry is gone with the page, so the clock can never send the file again.
      expect(clock.pending()).toBe(0)
      act(() => {
        clock.advance(2000)
      })
      expect(calls.uploads).toHaveLength(1)
    })

    it('409 idempotency_in_progress that has finished by the retry shows the first import', async () => {
      mockContacts({ lists: [] })
      let n = 0
      const calls = mockContactImport({
        start: [
          () => {
            n += 1
            return n === 1
              ? problem(409, 'idempotency_in_progress')
              : HttpResponse.json(importFixture({ rows_total: 9, status: 'completed', rows_ok: 9 }), { status: 202 })
          },
        ],
        get: () => importFixture({ rows_total: 9, status: 'completed', rows_ok: 9 }),
      })
      const clock = createTestClock(0)
      const user = userEvent.setup()
      renderRouted(routes, { route, clock })
      await pick(user)
      await user.click(screen.getByRole('checkbox', { name: ATTEST }))
      await user.click(start())
      await waitFor(() => {
        expect(clock.pending()).toBeGreaterThan(0)
      })
      act(() => {
        clock.advance(2000)
      })
      expect(await screen.findByText('9 contacts imported')).toBeInTheDocument()
      expect(calls.uploads).toHaveLength(2)
    })

    it('422 idempotency_key_reused gets a new key and a "Start again" button', async () => {
      mockContacts({ lists: [] })
      let n = 0
      const calls = mockContactImport({
        start: [
          () => {
            n += 1
            return n === 1
              ? problem(422, 'idempotency_key_reused')
              : HttpResponse.json(importFixture(), { status: 202 })
          },
        ],
      })
      const user = userEvent.setup()
      renderRouted(routes, { route })
      await pick(user)
      await user.click(screen.getByRole('checkbox', { name: ATTEST }))
      await user.click(start())
      expect(await screen.findByRole('alert')).toHaveTextContent(contacts.import.error.idempotency_key_reused)
      await user.click(screen.getByRole('button', { name: 'Start again' }))
      await waitFor(() => {
        expect(calls.uploads).toHaveLength(2)
      })
      expect(calls.uploads[1].key).not.toBe(calls.uploads[0].key)
      await waitFor(() => {
        expect(screen.queryByRole('alert')).toBeNull()
      })
    })
  })

  it('owner only', async () => {
    mockContacts({ lists: [] })
    renderRouted(routes, {
      route,
      actAs: 'owner-1',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'publish' })],
    })
    expect(await screen.findByText(common.workspace.ownerOnly.title)).toBeInTheDocument()
    expect(screen.queryByLabelText('CSV file')).toBeNull()
  })

  it('rtl render', async () => {
    mockContacts({ lists: [] })
    const user = userEvent.setup()
    renderRouted(routes, { route })
    await pick(user, csv('email,consent source,name\nمنى@example.com,نموذج,منى\n'))
    const table = screen.getByRole('table', { name: 'Preview' })
    for (const text of ['منى@example.com', 'نموذج', 'منى']) {
      expect(within(table).getByText(text)).toHaveAttribute('dir', 'auto')
    }
  })
})
