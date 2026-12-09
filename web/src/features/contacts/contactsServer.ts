import { http, HttpResponse } from 'msw'
import { API } from '@/test/fixtures'
import { server } from '@/test/server'
import type { Contact, ContactImport, ContactList, Suppression } from './queries'

export const contactFixture = (over: Partial<Contact> = {}): Contact => ({
  id: 'c1',
  email: 'ada@example.com',
  first_name: 'Ada',
  last_name: 'Lovelace',
  locale: 'en-US',
  status: 'subscribed',
  status_changed_at: '2030-01-01T00:00:00Z',
  tags: ['vip'],
  fields: {},
  consent_source: 'signup form',
  consent_at: '2030-01-01T00:00:00Z',
  created_at: '2030-01-01T00:00:00Z',
  updated_at: '2030-01-02T00:00:00Z',
  ...over,
})

export const listFixture = (over: Partial<ContactList> = {}): ContactList => ({
  id: 'l1',
  name: 'Newsletter',
  members: 3,
  created_at: '2030-01-01T00:00:00Z',
  updated_at: '2030-01-02T00:00:00Z',
  ...over,
})

export const suppressionFixture = (over: Partial<Suppression> = {}): Suppression => ({
  id: 's1',
  reason: 'bounced',
  email: 'bounce@example.com',
  contact_id: 'c2',
  at: '2030-02-01T00:00:00Z',
  ...over,
})

interface Seed {
  contacts?: Contact[]
  lists?: ContactList[]
  /** List ID -> IDs of its contacts. */
  members?: Record<string, string[]>
  suppressions?: Suppression[]
}

const page = <T>(data: T[]) => ({ data, page: 1, page_size: 20, total: data.length })

/** A contacts backend over what `seed` holds; it records every query string and write. */
export function mockContacts(seed: Seed = {}) {
  const contacts = seed.contacts ?? []
  const lists = seed.lists ?? []
  const members = seed.members ?? {}
  const suppressions = seed.suppressions ?? []
  const calls = {
    contactQueries: [] as URLSearchParams[],
    posts: [] as Record<string, unknown>[],
    patches: [] as { id: string; body: Record<string, unknown> }[],
    deletedContacts: [] as string[],
    createdLists: [] as unknown[],
    renamedLists: [] as { id: string; body: unknown }[],
    deletedLists: [] as string[],
    added: [] as string[],
    removed: [] as string[],
    removedSuppressions: [] as string[],
  }
  const listsOf = (contactId: string) =>
    lists.filter((l) => Object.hasOwn(members, l.id) && members[l.id].includes(contactId))
  server.use(
    http.get(`${API}/api/v1/contacts`, ({ request }) => {
      calls.contactQueries.push(new URL(request.url).searchParams)
      return HttpResponse.json(page(contacts))
    }),
    http.post(`${API}/api/v1/contacts`, async ({ request }) => {
      const body = (await request.json()) as Record<string, unknown>
      calls.posts.push(body)
      const made = contactFixture({ id: 'new', ...(body as Partial<Contact>) })
      return HttpResponse.json(made, { status: 201 })
    }),
    http.get(`${API}/api/v1/contacts/:id/lists`, ({ params }) => HttpResponse.json(listsOf(String(params.id)))),
    http.get(`${API}/api/v1/contacts/:id`, ({ params }) => {
      const found = contacts.find((c) => c.id === params.id)
      return found ? HttpResponse.json(found) : HttpResponse.json({ code: 'not_found' }, { status: 404 })
    }),
    http.patch(`${API}/api/v1/contacts/:id`, async ({ request, params }) => {
      const body = (await request.json()) as Record<string, unknown>
      calls.patches.push({ id: String(params.id), body })
      const found = contacts.find((c) => c.id === params.id) ?? contactFixture()
      Object.assign(found, body)
      return HttpResponse.json(found)
    }),
    http.delete(`${API}/api/v1/contacts/:id`, ({ params }) => {
      calls.deletedContacts.push(String(params.id))
      return new HttpResponse(null, { status: 204 })
    }),
    http.get(`${API}/api/v1/contact-lists`, () => HttpResponse.json(page(lists))),
    http.post(`${API}/api/v1/contact-lists`, async ({ request }) => {
      const body = (await request.json()) as { name: string }
      calls.createdLists.push(body)
      return HttpResponse.json(listFixture({ id: 'new-list', name: body.name, members: 0 }), { status: 201 })
    }),
    http.patch(`${API}/api/v1/contact-lists/:id`, async ({ request, params }) => {
      const body = (await request.json()) as { name: string }
      calls.renamedLists.push({ id: String(params.id), body })
      return HttpResponse.json(listFixture({ id: String(params.id), name: body.name }))
    }),
    http.delete(`${API}/api/v1/contact-lists/:id`, ({ params }) => {
      calls.deletedLists.push(String(params.id))
      return new HttpResponse(null, { status: 204 })
    }),
    http.put(`${API}/api/v1/contact-lists/:id/members/:contactId`, ({ params }) => {
      calls.added.push(`${String(params.id)}:${String(params.contactId)}`)
      ;(members[String(params.id)] ??= []).push(String(params.contactId))
      return new HttpResponse(null, { status: 204 })
    }),
    http.delete(`${API}/api/v1/contact-lists/:id/members/:contactId`, ({ params }) => {
      calls.removed.push(`${String(params.id)}:${String(params.contactId)}`)
      members[String(params.id)] = (members[String(params.id)] ?? []).filter((c) => c !== params.contactId)
      return new HttpResponse(null, { status: 204 })
    }),
    http.get(`${API}/api/v1/suppressions`, () => HttpResponse.json(page(suppressions))),
    http.delete(`${API}/api/v1/suppressions/:id`, ({ params }) => {
      calls.removedSuppressions.push(String(params.id))
      return new HttpResponse(null, { status: 204 })
    }),
  )
  return calls
}

/** Answers a write with a problem document. */
export function problem(status: number, code: string, extra: Record<string, unknown> = {}) {
  return HttpResponse.json({ code, ...extra }, { status, headers: { 'Content-Type': 'application/problem+json' } })
}

export const importFixture = (over: Partial<ContactImport> = {}): ContactImport => ({
  id: 'imp1',
  attested_at: '2030-03-01T00:00:00Z',
  created_at: '2030-03-01T00:00:00Z',
  updated_at: '2030-03-01T00:00:00Z',
  list_id: null,
  report: { entries: [], totals: {} },
  rows_ok: 0,
  rows_rejected: 0,
  rows_total: 3,
  status: 'processing',
  ...over,
})

/** What one `POST /contacts/import` carried, read back from the multipart body. */
export interface ImportUpload {
  key: string | null
  contentType: string | null
  options: Record<string, unknown>
  /** Whether a `file` part came after the options. Its bytes cannot be read here: see `multipartParts`. */
  hasFile: boolean
  /** The part names in the order they were sent. */
  order: string[]
}

/**
 * The parts of a multipart body, by field name. Read by hand: the test environment's `FormData` and the one the
 * request parser expects are different classes, so `request.formData()` cannot read what the page sent, and a file
 * part arrives empty (a test that needs the file's bytes spies on `FormData.prototype.append`).
 */
function multipartParts(body: string, contentType: string) {
  const boundary = /boundary=(?:"([^"]+)"|([^;]+))/.exec(contentType)
  const out: Partial<Record<string, { body: string; filename?: string }>> = {}
  if (!boundary) return out
  for (const part of body.split(`--${boundary.slice(1).find(Boolean) ?? ''}`)) {
    const split = part.indexOf('\r\n\r\n')
    if (split < 0) continue
    const head = part.slice(0, split)
    const name = /name="([^"]*)"/.exec(head)?.[1]
    if (name === undefined) continue
    out[name] = { body: part.slice(split + 4).replace(/\r\n$/, ''), filename: /filename="([^"]*)"/.exec(head)?.[1] }
  }
  return out
}

/**
 * The import routes: `start` answers each upload (in order, the last repeating), `get` answers the status
 * route. Every upload and every status read is recorded.
 */
export function mockContactImport(opts: { start?: (() => Response)[]; get?: () => ContactImport } = {}) {
  const calls = { uploads: [] as ImportUpload[], gets: 0, exports: [] as URLSearchParams[] }
  const answers = opts.start ?? [() => HttpResponse.json(importFixture(), { status: 202 })]
  server.use(
    http.post(`${API}/api/v1/contacts/import`, async ({ request }) => {
      const contentType = request.headers.get('content-type')
      const parts = multipartParts(await request.text(), contentType ?? '')
      calls.uploads.push({
        key: request.headers.get('idempotency-key'),
        contentType,
        options: JSON.parse(parts.options?.body ?? 'null') as Record<string, unknown>,
        hasFile: parts.file !== undefined,
        order: Object.keys(parts),
      })
      const answer = answers[Math.min(calls.uploads.length, answers.length) - 1]
      return answer()
    }),
    http.get(`${API}/api/v1/contacts/imports/:id`, () => {
      calls.gets += 1
      return HttpResponse.json((opts.get ?? (() => importFixture()))())
    }),
    http.get(`${API}/api/v1/contacts/export`, ({ request }) => {
      calls.exports.push(new URL(request.url).searchParams)
      return new HttpResponse('email,status\nada@example.com,subscribed\n', {
        headers: { 'Content-Type': 'text/csv; charset=utf-8' },
      })
    }),
  )
  return calls
}
