import { http, HttpResponse } from 'msw'
import { API } from '@/test/fixtures'
import { server } from '@/test/server'
import type { Contact, ContactList, Suppression } from './queries'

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
