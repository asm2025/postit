import type { components } from '@/api/schema'

export const API = 'http://api.test'

export type User = components['schemas']['UserDto']
export type Me = components['schemas']['MeDto']

export function userFixture(over: Partial<User> = {}): User {
  return {
    id: '00000000-0000-7000-8000-000000000001',
    email: 'user@postit.com',
    email_verified: true,
    display_name: 'Test User',
    role: 'member',
    status: 'active',
    approved_at: null,
    approved_by: null,
    last_seen_at: null,
    created_at: '2026-10-01T10:00:00Z',
    updated_at: '2026-10-01T10:00:00Z',
    ...over,
  }
}

export function meFixture(over: Partial<Me> = {}): Me {
  return { ...userFixture(), account_url: null, ...over }
}

export type Workspace = components['schemas']['WorkspaceDto']

/** The user's own workspace, as `GET /me/workspaces` lists it first. */
export function ownWorkspaceFixture(over: Partial<Workspace> = {}): Workspace {
  return {
    own: true,
    owner: { id: '00000000-0000-7000-8000-000000000001', display_name: 'Test User', status: 'active' },
    ...over,
  }
}

/** A workspace the user reaches through a live grant. */
export function delegatedWorkspaceFixture(owner: string, over: Partial<Workspace> = {}): Workspace {
  return {
    own: false,
    owner: { id: owner, display_name: 'Olive Owner', status: 'active' },
    level: 'publish',
    all_accounts: true,
    account_ids: null,
    delegation_id: '00000000-0000-7000-8000-0000000000d1',
    ...over,
  }
}

export type Notification = components['schemas']['NotificationDto']

/** A notification of `kind`, with a payload that names an account and a grant, whichever kind reads which. */
export function notificationFixture(kind: Notification['kind'], over: Partial<Notification> = {}): Notification {
  return {
    id: '018f0000-0000-7000-8000-0000000000aa',
    kind,
    severity: 'info',
    created_at: '2026-11-20T10:00:00Z',
    read_at: null,
    owner_id: '00000000-0000-7000-8000-000000000001',
    payload: {
      account: { account_id: '018f0000-0000-7000-8000-0000000000ac', account_name: 'Shop', platform: 'p1' },
      delegation_id: '018f0000-0000-7000-8000-0000000000d1',
      job_id: '018f0000-0000-7000-8000-0000000000e1',
      event: 'granted',
      party_name: 'Olive Owner',
    } as unknown as Notification['payload'],
    ...over,
  }
}

export type Account = components['schemas']['AccountDto']

export function accountFixture(over: Partial<Account> = {}): Account {
  return {
    id: '018f0000-0000-7000-8000-0000000000a1',
    platform: 'p1',
    display_name: 'Shop',
    remote_account_id: 'remote-1',
    formats: null,
    status: 'active',
    test_account: false,
    last_checked_at: '2026-11-20T10:00:00Z',
    created_at: '2026-10-01T10:00:00Z',
    updated_at: '2026-10-01T10:00:00Z',
    ...over,
  }
}

export type Platform = components['schemas']['AgentDescriptor']

/** A platform as `GET /platforms` lists it: credentials by default, no steps. */
export function platformFixture(id: string, name: string, over: Partial<Platform> = {}): Platform {
  return {
    platform: id,
    display_name: name,
    brand_color: '#336699',
    kind: 'broadcast',
    connect: { method: 'credentials', schema: { type: 'object', properties: {}, additionalProperties: false } },
    guide: { steps: [], url: null },
    capabilities: [],
    config_schema_version: 1,
    formats: [],
    quota_buckets: [],
    options_schema: { type: 'object', properties: {}, additionalProperties: false },
    ...over,
  } as Platform
}

export type Post = components['schemas']['PostDto']

/** A saved draft post with no media, targets, or overrides. */
export function postFixture(over: Partial<Post> = {}): Post {
  return {
    id: '018f0000-0000-7000-8000-0000000000b1',
    kind: 'post',
    text: 'Hello',
    link: null,
    tags: [],
    disclose_ai_generated: false,
    campaign_id: null,
    status: 'draft',
    version: 1,
    has_live_history: false,
    created_at: '2030-01-01T00:00:00Z',
    updated_at: '2030-01-01T00:00:00Z',
    media: [],
    targets: [],
    overrides: [],
    last_published: [],
    ...over,
  }
}

export type Preferences = components['schemas']['PreferencesDto']

/** Every notification kind with its switches, critical kinds first; `email` is null where a kind is never emailed. */
export function preferencesFixture(over: Partial<Preferences> = {}): Preferences {
  const email = (kind: Preferences['switches'][number]['kind']) => ({ kind, push: true, email: true })
  return {
    locale: 'en-US',
    timezone: 'UTC',
    week_starts_on: null,
    work_days: null,
    email_notifications: true,
    comment_digest: false,
    store_ai_prompts: false,
    checklist_dismissed: false,
    // Setup finished: the shell sends a user who has not finished it to /setup, which most pages' tests do not want.
    setup_completed_at: '2026-11-01T10:00:00Z',
    switches: [
      email('delivery_failed'),
      email('job_partial'),
      { kind: 'delivery_published', push: false, email: null },
      { kind: 'new_comments', push: true, email: null },
    ],
    ...over,
  }
}
