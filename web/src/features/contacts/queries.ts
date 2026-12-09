import { keepPreviousData, useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useApi } from '@/api/ApiContext'
import { useCachedQuery } from '@/api/cachedQuery'
import { ensureOk, unwrap } from '@/api/client'
import type { components } from '@/api/schema'
import { useWsKey } from '@/workspace/keys'

export type Contact = components['schemas']['ContactDto']
export type ContactStatus = components['schemas']['ContactStatusDto']
export type ContactInput = components['schemas']['CreateContactRequest']
export type ContactPatch = components['schemas']['UpdateContactRequest']
export type ContactImport = components['schemas']['ContactImportDto']
export type ContactList = components['schemas']['ContactListDto']
export type Suppression = components['schemas']['SuppressionDto']
export type SuppressionReason = components['schemas']['SuppressionReasonDto']

/** Every status a contact can have, in the order a filter lists them. */
export const CONTACT_STATUSES: readonly ContactStatus[] = ['subscribed', 'unsubscribed', 'bounced', 'complained']
/** Every reason an address is on the do-not-email list. */
export const SUPPRESSION_REASONS: readonly SuppressionReason[] = ['unsubscribed', 'bounced', 'complained', 'manual']

/** An empty filter is no filter. */
const blank = (value: string | undefined) => (value === '' ? undefined : value)

export interface ContactFilters {
  q?: string
  listId?: string
  tag?: string
  status?: ContactStatus
  page: number
  pageSize: number
}

/** The workspace's contacts, one page, narrowed by search text, list, tag, and status. */
export function useContacts({ q, listId, tag, status, page, pageSize }: ContactFilters) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('contacts', 'page', q ?? '', listId ?? '', tag ?? '', status ?? '', page, pageSize),
    queryFn: () =>
      unwrap(
        api.GET('/api/v1/contacts', {
          params: {
            query: {
              q: blank(q),
              list_id: blank(listId),
              tag: blank(tag),
              status,
              page,
              page_size: pageSize,
            },
          },
        }),
      ),
    placeholderData: keepPreviousData,
  })
}

function useContactKey() {
  const key = useWsKey()
  return (id: string) => key('contacts', 'one', id)
}

export function useContact(id: string) {
  const api = useApi()
  const contactKey = useContactKey()
  return useQuery({
    queryKey: contactKey(id),
    queryFn: () => unwrap(api.GET('/api/v1/contacts/{id}', { params: { path: { id } } })),
  })
}

/** The contact `useContact` loaded, read from the cache for the breadcrumb: never sends a request. */
export function useContactCached(id: string) {
  const contactKey = useContactKey()
  return useCachedQuery<Contact>(contactKey(id))
}

/** The lists one contact is in. */
export function useContactListsOf(id: string) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('contacts', 'lists-of', id),
    queryFn: () => unwrap(api.GET('/api/v1/contacts/{id}/lists', { params: { path: { id } } })),
  })
}

/** Creates a contact (an existing address is updated, and still answers 201), or patches one. */
export function useSaveContact() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: ({ id, body }: { id?: string; body: ContactInput | ContactPatch }) =>
      id === undefined
        ? unwrap(api.POST('/api/v1/contacts', { body: body as ContactInput }))
        : unwrap(api.PATCH('/api/v1/contacts/{id}', { params: { path: { id } }, body })),
    onSuccess: () => qc.invalidateQueries({ queryKey: key('contacts') }),
  })
}

export function useDeleteContact() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: (id: string) => ensureOk(api.DELETE('/api/v1/contacts/{id}', { params: { path: { id } } })),
    onSuccess: (_data, id) => {
      // The deleted contact's own queries are marked stale but not read again: its page is leaving, and a read now
      // would answer 404 on screen first. Nothing waits on the rest, so the page leaves at once.
      const own = (q: { queryKey: readonly unknown[] }) => q.queryKey.includes(id)
      void qc.invalidateQueries({ queryKey: key('contacts'), predicate: (q) => !own(q) })
      void qc.invalidateQueries({ queryKey: key('contacts'), predicate: own, refetchType: 'none' })
    },
  })
}

/** The workspace's contact lists with their member counts. */
export function useContactLists(page: number, pageSize: number) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('contacts', 'lists', page, pageSize),
    queryFn: () => unwrap(api.GET('/api/v1/contact-lists', { params: { query: { page, page_size: pageSize } } })),
    placeholderData: keepPreviousData,
  })
}

/** Every contact list of the workspace, whatever the page size: pages are read until the total is met. */
export function useAllContactLists() {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('contacts', 'lists', 'all'),
    queryFn: async () => {
      const pageSize = 100 // the server's largest
      const out: ContactList[] = []
      for (let page = 1; ; page += 1) {
        const res = await unwrap(api.GET('/api/v1/contact-lists', { params: { query: { page, page_size: pageSize } } }))
        out.push(...res.data)
        if (page * pageSize >= res.total || res.data.length === 0) return out
      }
    },
  })
}

/** Creates a list, or renames one. */
export function useSaveList() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: ({ id, name }: { id?: string; name: string }) =>
      id === undefined
        ? unwrap(api.POST('/api/v1/contact-lists', { body: { name } }))
        : unwrap(api.PATCH('/api/v1/contact-lists/{id}', { params: { path: { id } }, body: { name } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: key('contacts') }),
  })
}

export function useDeleteList() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: (id: string) => ensureOk(api.DELETE('/api/v1/contact-lists/{id}', { params: { path: { id } } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: key('contacts') }),
  })
}

/** Adds a contact to a list or removes it. Refreshes the lists and each contact's lists, since both show it. */
export function useListMembership() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: ({ listId, contactId, member }: { listId: string; contactId: string; member: boolean }) => {
      const params = { params: { path: { id: listId, contact_id: contactId } } }
      return member
        ? ensureOk(api.PUT('/api/v1/contact-lists/{id}/members/{contact_id}', params))
        : ensureOk(api.DELETE('/api/v1/contact-lists/{id}/members/{contact_id}', params))
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: key('contacts') }),
  })
}

export function useSuppressions(page: number, pageSize: number) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('contacts', 'suppressions', page, pageSize),
    queryFn: () => unwrap(api.GET('/api/v1/suppressions', { params: { query: { page, page_size: pageSize } } })),
    placeholderData: keepPreviousData,
  })
}

/** Takes a bounce off the do-not-email list; the contact's status changes too, so contacts refresh. */
export function useRemoveSuppression() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: (id: string) => ensureOk(api.DELETE('/api/v1/suppressions/{id}', { params: { path: { id } } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: key('contacts') }),
  })
}

/**
 * The owner's contacts as CSV, handed to the browser as a download named for `date` (`YYYY-MM-DD`). The route needs
 * the bearer token, so the file is fetched through the API client; its bytes live in memory until the download starts,
 * and its object URL is revoked right after. Never stored.
 */
export function useExportContacts() {
  const api = useApi()
  return useMutation({
    mutationFn: async ({ listId, date }: { listId?: string; date: string }) => {
      const blob = await unwrap(
        api.GET('/api/v1/contacts/export', {
          params: { query: { list_id: blank(listId) } },
          parseAs: 'blob',
        }),
      )
      const url = URL.createObjectURL(blob)
      const link = document.createElement('a')
      link.href = url
      link.download = `contacts-${date}.csv`
      document.body.append(link)
      link.click()
      link.remove()
      URL.revokeObjectURL(url)
    },
  })
}
