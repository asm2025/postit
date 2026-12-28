import type { components } from '@/api/schema'

export type PostDto = components['schemas']['PostDto']
export type PostOverride = components['schemas']['PostOverride']
export type PostStatusDto = components['schemas']['PostStatusDto']
export type LastPublishedDto = components['schemas']['LastPublishedDto']
export type AiDraftDto = components['schemas']['AiDraftDto']

export interface BaseFields {
  text: string
  link: string | null
  tags: string[]
  media: { media_id: string; alt_text: string | null }[]
  disclose_ai_generated: boolean
  campaign_id: string | null
}

/** What one target changes: its own text, link, tags, media subset, or email document, and its publish options. */
export interface TargetOverride {
  /** Never carries `options`: those live beside it, in one place. */
  patch: PostOverride
  options: Record<string, unknown>
}

interface Content {
  base: BaseFields
  targets: string[]
  overrides: Record<string, TargetOverride>
}

export interface ComposerState extends Content {
  postId: string | null
  /** The `ETag` header of the last answer, sent back as `If-Match`; never built from `version`. */
  etag: string | null
  version: number | null
  status: PostStatusDto | null
  /** Whether any publish job of the post was live: deleting it then needs `publish`, whatever its status. */
  hasLiveHistory: boolean
  /** The generation (D4c) this draft was made from; sent when it differs from `saved.generationId`. */
  generationId: string | null
  /**
   * The shared post, the overrides, and the generation as they were just before the last AI draft was applied, for
   * one "Undo AI draft". Cleared by any later edit and by a reload; a save keeps it.
   */
  beforeDraft: Pick<ComposerState, 'base' | 'overrides' | 'generationId'> | null
  /** What the server holds; null until the post is created. */
  saved: (Content & { generationId: string | null }) | null
  lastPublished: LastPublishedDto[]
}

/**
 * The unsaved work a conflict keeps: only what the user changed, so putting it back over a newer version keeps what
 * the other tab saved in every field the user did not touch.
 */
export interface UnsavedSnapshot {
  /** The fields of the shared post the user changed. */
  base: Partial<BaseFields>
  /** The accounts picked, when the user changed them; null when they did not. */
  targets: string[] | null
  /** The overrides the user added or changed, whole. */
  overrides: Record<string, TargetOverride>
  /** Accounts whose override the user removed. */
  removed: string[]
  /** The AI generation the unsaved text came from and the server has not linked yet, if any. */
  generationId: string | null
}

export type ComposerAction =
  | { type: 'load'; post: PostDto; etag: string | null }
  | { type: 'setBase'; patch: Partial<BaseFields> }
  | { type: 'setTargets'; targets: string[] }
  | { type: 'setOverride'; account: string; override: TargetOverride | null }
  | { type: 'applyDraft'; draft: AiDraftDto; generationId: string; sent: string[] }
  | { type: 'undoDraft' }
  | { type: 'saved'; post: PostDto; etag: string | null }
  | {
      type: 'savedStep'
      post: PostDto
      etag: string | null
      part: 'base' | { account: string }
      /** The generation the save sent with the shared post, linked once its `base` step is answered. */
      generationId: string | null
    }
  | { type: 'overrideGone'; account: string }
  | { type: 'reapply'; snapshot: UnsavedSnapshot }

const emptyBase = (): BaseFields => ({
  text: '',
  link: null,
  tags: [],
  media: [],
  disclose_ai_generated: false,
  campaign_id: null,
})

export function emptyState(): ComposerState {
  return {
    postId: null,
    etag: null,
    version: null,
    status: null,
    hasLiveHistory: false,
    base: emptyBase(),
    targets: [],
    overrides: {},
    generationId: null,
    beforeDraft: null,
    saved: null,
    lastPublished: [],
  }
}

function withoutOptions(patch: PostOverride | undefined): PostOverride {
  if (!patch) return {}
  const rest = { ...patch }
  delete rest.options
  return rest
}

/** `patch` without the fields that say what the shared post already says. */
function differingFrom(shared: Pick<BaseFields, 'text' | 'link' | 'tags'>, patch: PostOverride): PostOverride {
  const out = { ...patch }
  if (out.text !== undefined && out.text === shared.text) delete out.text
  if (out.link !== undefined && out.link === shared.link) delete out.link
  const sameTags = (a: readonly string[], b: readonly string[]) =>
    a.length === b.length && a.every((t, i) => t === b[i])
  if (out.tags && sameTags(out.tags, shared.tags)) delete out.tags
  return out
}

function baseOf(post: PostDto): BaseFields {
  return {
    text: post.text,
    link: post.link ?? null,
    tags: [...post.tags],
    media: [...post.media]
      .sort((a, b) => (a.position ?? 0) - (b.position ?? 0))
      .map((m) => ({ media_id: m.media_id, alt_text: m.alt_text ?? null })),
    disclose_ai_generated: post.disclose_ai_generated,
    campaign_id: post.campaign_id ?? null,
  }
}

function overridesOf(post: PostDto): Record<string, TargetOverride> {
  const out: Record<string, TargetOverride> = {}
  for (const o of post.overrides) {
    out[o.account_id] = { patch: withoutOptions(o.patch), options: { ...o.options } }
  }
  return out
}

function contentOf(post: PostDto): Content {
  return { base: baseOf(post), targets: [...post.targets], overrides: overridesOf(post) }
}

function fromPost(post: PostDto, etag: string | null, generationId: string | null): ComposerState {
  const content = contentOf(post)
  return {
    postId: post.id,
    etag,
    version: post.version,
    status: post.status,
    hasLiveHistory: post.has_live_history,
    ...content,
    generationId,
    beforeDraft: null,
    saved: { ...structuredClone(content), generationId },
    lastPublished: post.last_published,
  }
}

/**
 * JSON with sorted keys, so two equal values compare equal whatever order they were built in. A key holding `null`
 * counts as missing: the server leaves out an empty optional field (an email's `preheader`) that the client holds as
 * `null`, and a saved post must not look changed because of it.
 */
function stable(value: unknown): string {
  return JSON.stringify(value, (_key, v: unknown) =>
    v && typeof v === 'object' && !Array.isArray(v)
      ? Object.fromEntries(
          Object.entries(v as Record<string, unknown>)
            .filter(([, x]) => x !== null)
            .sort(([a], [b]) => a.localeCompare(b)),
        )
      : v,
  )
}

const sameValue = (a: unknown, b: unknown) => stable(a) === stable(b)
const sorted = (xs: string[]) => [...xs].sort()
/**
 * An override as it is compared. A `link` of `null` takes the shared link off this account, which is not the same as
 * having no `link`, so it is told apart here: `stable` counts a `null` as missing.
 */
const comparable = (o: TargetOverride | undefined) => o && { ...o, removesLink: o.patch.link === null }
const normalized = (c: Content) => ({
  base: c.base,
  targets: sorted(c.targets),
  overrides: Object.fromEntries(Object.entries(c.overrides).map(([account, o]) => [account, comparable(o)])),
})

/** The entries of `record` whose key passes `keep`, as a new object. */
function pick<T>(record: Record<string, T>, keep: (key: string) => boolean): Record<string, T> {
  return Object.fromEntries(Object.entries(record).filter(([k]) => keep(k)))
}

/**
 * The overrides once the post's media is `media`: a target's subset keeps only files the post still has, and is
 * dropped when the post has none left to choose from.
 */
function prunedMedia(
  overrides: Record<string, TargetOverride>,
  media: BaseFields['media'],
): Record<string, TargetOverride> {
  const ids = new Set(media.map((m) => m.media_id))
  const out: Record<string, TargetOverride> = {}
  for (const [account, o] of Object.entries(overrides)) {
    const subset = o.patch.media
    if (subset === undefined || subset === null || (ids.size > 0 && subset.every((id) => ids.has(id)))) {
      out[account] = o
      continue
    }
    const patch = { ...o.patch }
    if (ids.size === 0) delete patch.media
    else patch.media = subset.filter((id) => ids.has(id))
    out[account] = { ...o, patch }
  }
  return out
}

function pinnedTo(base: BaseFields): TargetOverride {
  return { patch: { text: base.text, tags: [...base.tags], link: base.link }, options: {} }
}

export function reduce(state: ComposerState, action: ComposerAction): ComposerState {
  switch (action.type) {
    case 'load':
      return fromPost(action.post, action.etag, null)
    case 'setBase': {
      const base = { ...state.base, ...action.patch }
      const overrides = action.patch.media ? prunedMedia(state.overrides, base.media) : state.overrides
      return { ...state, base, overrides, beforeDraft: null }
    }
    case 'setTargets': {
      const overrides = pick(state.overrides, (a) => action.targets.includes(a))
      return { ...state, targets: action.targets, overrides, beforeDraft: null }
    }
    case 'setOverride': {
      const overrides = pick(state.overrides, (a) => a !== action.account)
      if (action.override !== null) {
        overrides[action.account] = {
          patch: withoutOptions(action.override.patch),
          options: action.override.options,
        }
      }
      return { ...state, overrides, beforeDraft: null }
    }
    case 'applyDraft': {
      const overrides = { ...state.overrides }
      // A target the draft was not made for keeps the text it has now, since the shared post is about to change.
      for (const account of state.targets) {
        if (!action.sent.includes(account) && !(account in overrides)) overrides[account] = pinnedTo(state.base)
      }
      const { text, link, tags } = action.draft.post
      const shared = { text, link: link ?? null, tags: tags ?? [] }
      const empty = new Set<string>()
      for (const [account, patch] of Object.entries(action.draft.overrides)) {
        // A target removed while the draft was being written gets nothing: no save would ever write or clear it.
        if (!state.targets.includes(account)) continue
        const own = {
          patch: differingFrom(shared, withoutOptions(patch)),
          options: account in overrides ? overrides[account].options : {},
        }
        // An override that repeats the shared post says nothing: the account uses the shared post.
        if (Object.keys(own.patch).length > 0 || Object.keys(own.options).length > 0) overrides[account] = own
        else empty.add(account)
      }
      return {
        ...state,
        base: { ...state.base, text, link: link ?? null, tags: tags ?? [], disclose_ai_generated: true },
        overrides: pick(overrides, (account) => !empty.has(account)),
        generationId: action.generationId,
        beforeDraft: {
          base: structuredClone(state.base),
          overrides: structuredClone(state.overrides),
          generationId: state.generationId,
        },
      }
    }
    case 'undoDraft': {
      const before = state.beforeDraft
      if (before === null) return state
      return { ...state, ...structuredClone(before), beforeDraft: null }
    }
    case 'saved': {
      // The server's answer is the whole truth; the draft's generation is now linked to it.
      return { ...fromPost(action.post, action.etag, state.generationId), beforeDraft: state.beforeDraft }
    }
    case 'savedStep': {
      const server = contentOf(action.post)
      const saved = state.saved ?? { ...emptyContent(), generationId: null }
      const next = { ...saved }
      if (action.part === 'base') {
        next.base = server.base
        next.targets = server.targets
        // What the request sent, not the newest: a draft applied while it ran is still to be linked.
        next.generationId = action.generationId
      } else {
        const { account } = action.part
        next.overrides = pick(saved.overrides, (a) => a !== account)
        if (account in server.overrides) next.overrides[account] = server.overrides[account]
      }
      return {
        ...state,
        postId: action.post.id,
        etag: action.etag,
        version: action.post.version,
        status: action.post.status,
        hasLiveHistory: action.post.has_live_history,
        lastPublished: action.post.last_published,
        saved: next,
      }
    }
    case 'overrideGone': {
      if (!state.saved) return state
      const overrides = pick(state.saved.overrides, (a) => a !== action.account)
      return { ...state, saved: { ...state.saved, overrides } }
    }
    case 'reapply': {
      const { snapshot } = action
      const targets = snapshot.targets ?? state.targets
      const overrides = {
        ...pick(state.overrides, (a) => !snapshot.removed.includes(a)),
        ...snapshot.overrides,
      }
      return {
        ...state,
        base: { ...state.base, ...structuredClone(snapshot.base) },
        targets,
        overrides: pick(overrides, (a) => targets.includes(a)),
        generationId: snapshot.generationId ?? state.generationId,
        beforeDraft: null,
      }
    }
  }
}

function emptyContent(): Content {
  return { base: emptyBase(), targets: [], overrides: {} }
}

/** Whether what the user sees differs from what the server holds (or, for a new post, from an empty one). */
export function isDirty(state: ComposerState): boolean {
  const reference = state.saved ?? emptyContent()
  return !sameValue(normalized(state), normalized(reference))
}

/** The overrides to write after the post itself: those new or changed (`put`) and those gone (`remove`). */
export function changedOverrides(state: ComposerState): { put: string[]; remove: string[] } {
  const saved = state.saved?.overrides ?? {}
  const put = Object.keys(state.overrides).filter(
    (a) => state.targets.includes(a) && !sameValue(comparable(state.overrides[a]), comparable(saved[a])),
  )
  const remove = Object.keys(saved).filter((a) => !(a in state.overrides))
  return { put, remove }
}

/** Whether the shared post or its targets differ from the server's: the part a `PATCH` carries. */
export function baseChanged(state: ComposerState): boolean {
  const saved = state.saved ?? emptyContent()
  return !sameValue(state.base, saved.base) || !sameValue(sorted(state.targets), sorted(saved.targets))
}

/** The fields of ase that differ from 
eference, copied. */
export function changedFields(base: BaseFields, reference: BaseFields): Partial<BaseFields> {
  const keys = Object.keys(base) as (keyof BaseFields)[]
  return structuredClone(
    Object.fromEntries(keys.filter((k) => !sameValue(base[k], reference[k])).map((k) => [k, base[k]])),
  )
}

/** What a conflict must not lose: everything unsaved, in a form that can be put back over a newer version. */
export function snapshotOf(state: ComposerState): UnsavedSnapshot {
  const { put, remove } = changedOverrides(state)
  const saved = state.saved ?? emptyContent()
  return {
    base: changedFields(state.base, saved.base),
    targets: sameValue(sorted(state.targets), sorted(saved.targets)) ? null : [...state.targets],
    overrides: Object.fromEntries(put.map((a) => [a, structuredClone(state.overrides[a])])),
    removed: remove,
    generationId: state.generationId !== (state.saved?.generationId ?? null) ? state.generationId : null,
  }
}

/** The fields of the shared post that differ from the server's, as a `PATCH` body (`null` clears one). */
export function basePatch(state: ComposerState): Record<string, unknown> {
  const saved = state.saved?.base ?? emptyBase()
  const { base } = state
  const body: Record<string, unknown> = {}
  if (base.text !== saved.text) body.text = base.text
  if (base.link !== saved.link) body.link = base.link
  if (!sameValue(base.tags, saved.tags)) body.tags = base.tags
  if (!sameValue(base.media, saved.media)) {
    body.media = base.media.map((m, position) => ({ media_id: m.media_id, position, alt_text: m.alt_text }))
  }
  if (base.disclose_ai_generated !== saved.disclose_ai_generated) {
    body.disclose_ai_generated = base.disclose_ai_generated
  }
  if (base.campaign_id !== saved.campaign_id) body.campaign_id = base.campaign_id
  const savedTargets = state.saved?.targets ?? []
  if (!sameValue(sorted(state.targets), sorted(savedTargets))) body.targets = state.targets
  // The generation links once; the server also accepts it again, so this is only to avoid the extra field.
  if (state.generationId !== null && state.generationId !== (state.saved?.generationId ?? null)) {
    body.generation_id = state.generationId
  }
  return body
}
