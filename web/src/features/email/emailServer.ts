import { http, HttpResponse } from 'msw'
import type { components } from '@/api/schema'
import { contactFixture, listFixture, mockContacts } from '@/features/contacts/contactsServer'
import type { Contact, ContactList } from '@/features/contacts/queries'
import { accountFixture, API, platformFixture, postFixture, type Post } from '@/test/fixtures'
import { mockPostsServer } from '@/test/postsServer'
import { server } from '@/test/server'
import { mediaFixture } from '@/test/uploadServer'
import type { EmailDocument } from './blocks'

type FormatSpec = components['schemas']['FormatSpec']
type Media = components['schemas']['MediaDto']

const format = (id: FormatSpec['id']): FormatSpec => ({
  id,
  media: { aspect_ratios: [], kinds: ['image'], max_count: 0, min_count: 0, mime_types: [], safe_zones: [] },
  text: { max: 100_000, measure: 'graphemes', required: false },
})

/** A direct agent that sends email: the editor is chosen by its `html_email` format. */
export const mailer = platformFixture('p3', 'Mailer', { kind: 'direct', formats: [format('html_email')] })
/** A direct agent that sends something else: no email editor, only the audience. */
export const texter = platformFixture('p4', 'Texter', { kind: 'direct', formats: [format('text')] })
export const chirper = platformFixture('p1', 'Chirper', { formats: [format('text')] })

export const newsletter = accountFixture({ id: 'a3', display_name: 'Newsletter', platform: 'p3' })
export const sms = accountFixture({ id: 'a4', display_name: 'Text alerts', platform: 'p4' })
export const shop = accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' })

/** The email agent's own options schema: open tracking only; the audience is not in it. */
export const mailerOptions = {
  type: 'object',
  properties: { open_tracking: { type: 'boolean', title: 'Open tracking', default: true } },
  additionalProperties: false,
}

export const documentFixture = (over: Partial<EmailDocument> = {}): EmailDocument => ({
  subject: 'Spring sale',
  preheader: null,
  language: 'en-US',
  blocks: [
    { type: 'heading', level: 'h1', text: 'Hello' },
    { type: 'text', text: 'Our sale starts today.' },
  ],
  ...over,
})

/** A post targeting the newsletter account, with `email` as its document (none when `null`). */
export function emailPost(
  email: EmailDocument | null,
  options: Record<string, unknown> = {},
  over: Partial<Post> = {},
) {
  return postFixture({
    id: 'p1',
    text: 'Shared words',
    targets: ['a3'],
    overrides:
      email || Object.keys(options).length > 0
        ? [{ account_id: 'a3', patch: email ? { email } : {}, options: options as never, updated_at: 'x' }]
        : [],
    ...over,
  })
}

/**
 * The composer's backend with an email account: posts, the accounts and agents, contact lists and contacts (for the
 * audience and the merge fields), the brand profile, and the media library.
 */
export function mockEmailServer(
  opts: {
    post?: Post
    lists?: ContactList[]
    contacts?: Contact[]
    brandLanguage?: string | null
    media?: Media[]
    validations?: components['schemas']['ValidationDto'][]
  } = {},
) {
  const posts = mockPostsServer({
    post: opts.post,
    accounts: [newsletter, sms, shop],
    platforms: [mailer, texter, chirper],
    publishOptions: { a3: mailerOptions },
    validations: opts.validations,
  })
  const contacts = mockContacts({
    lists: opts.lists ?? [listFixture(), listFixture({ id: 'l2', name: 'Customers', members: 12 })],
    contacts: opts.contacts ?? [contactFixture({ fields: { company: 'Acme' } as never })],
  })
  const media = opts.media ?? [mediaFixture({ id: 'm1', original_filename: 'cat.png', has_thumbnail: false })]
  server.use(
    http.get(`${API}/api/v1/brand-profile`, () =>
      HttpResponse.json({
        id: null,
        audience: '',
        avoid_words: [],
        default_language: opts.brandLanguage ?? null,
        description: '',
        examples: [],
        offerings: '',
      }),
    ),
    http.get(`${API}/api/v1/media`, () =>
      HttpResponse.json({ data: media, page: 1, page_size: 24, total: media.length }),
    ),
    http.get(`${API}/api/v1/media/:id`, ({ params }) => {
      const found = media.find((m) => m.id === params.id)
      return found ? HttpResponse.json(found) : HttpResponse.json({ code: 'not_found' }, { status: 404 })
    }),
  )
  const preview = mockEmailPreview()
  return { posts, contacts, preview }
}

export type EmailPreview = components['schemas']['EmailPreviewDto']

export interface PreviewCall {
  account: string
  body: { email: EmailDocument; options?: Record<string, unknown> }
}

export interface PreviewFault {
  status: number
  code: string
  retryAfter?: number
  violations?: { code: string; path?: string }[]
  /** The problem's `reason`, which names a cause the code alone does not. */
  reason?: string
}

/** The preview route: every call is recorded, a queued fault answers the next call, and `answer` builds the rest. */
export function mockEmailPreview() {
  const calls: PreviewCall[] = []
  const faults: (PreviewFault | 'ok')[] = []
  const state = {
    answer: (call: PreviewCall): EmailPreview => ({
      subject: call.body.email.subject,
      html: `<p>${call.body.email.subject}</p>`,
      text: `Text of ${call.body.email.subject}`,
      preheader: call.body.email.preheader ?? null,
      violations: [],
    }),
  }
  server.use(
    http.post(`${API}/api/v1/accounts/:id/email-preview`, async ({ request, params }) => {
      const call: PreviewCall = { account: String(params.id), body: (await request.json()) as PreviewCall['body'] }
      calls.push(call)
      const fault = faults.shift()
      if (fault && fault !== 'ok') {
        const headers: Record<string, string> = { 'Content-Type': 'application/problem+json' }
        if (fault.retryAfter !== undefined) headers['Retry-After'] = String(fault.retryAfter)
        return HttpResponse.json(
          { code: fault.code, status: fault.status, violations: fault.violations, reason: fault.reason },
          { status: fault.status, headers },
        )
      }
      return HttpResponse.json(state.answer(call))
    }),
  )
  return { calls, faults, state }
}
