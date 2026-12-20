import { useQueryClient } from '@tanstack/react-query'
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { useApi } from '@/api/ApiContext'
import { unwrapWithEtag } from '@/api/client'
import { ApiError } from '@/api/errors'
import { useWsKey } from '@/workspace/keys'
import { hasUnsavedWork, setUnsavedWork } from '@/workspace/dirtyGuard'
import { getActAs, subscribeActAs } from '@/workspace/store'
import type { TaggedPost } from './queries'
import {
  basePatch,
  changedOverrides,
  emptyState,
  isDirty,
  reduce,
  snapshotOf,
  changedFields,
  type BaseFields,
  type ComposerAction,
  type ComposerState,
  type PostDto,
  type UnsavedSnapshot,
} from './state'

/** Where the composer keeps the shared post when the server forces a workspace switch: this tab only. */
export const UNSAVED_DRAFT_KEY = 'postit.unsavedDraft'

interface StoredDraft {
  owner: string | null
  /** The post it was written in, or null for a post not saved yet: only that composer offers it. */
  postId: string | null
  base: Omit<BaseFields, 'media'>
}

export interface ComposerValue {
  state: ComposerState
  dispatch: (action: ComposerAction) => void
  /** The latest state, for a handler that must not see a stale render. */
  current: () => ComposerState
  /**
   * How many times the server's version replaced the draft (a conflict or a reload). A request that started at one
   * count and answers at another belongs to a draft that is gone.
   */
  loadCount: () => number
  dirty: boolean
  /** Writes what is unsaved; true when all of it is on the server, false when something stopped it. */
  save: () => Promise<boolean>
  /**
   * Reads the post again and shows the server's version. With `onlyIfClean` it leaves a draft that has unsaved
   * changes alone. Used after a publish (which changes `lastPublished` and the status) and after a conflict.
   */
  reload: (opts?: { onlyIfClean?: boolean }) => Promise<void>
  /** True while the first save of a new post is moving the page to the post's own address. */
  creating: () => boolean
  saving: boolean
  /** Why the last save stopped, unless it was a conflict (shown in `conflict`). */
  saveError: unknown
  /** The unsaved work a conflict (or a forced switch) kept, until it is reapplied or dismissed. */
  conflict: UnsavedSnapshot | null
  reapplyConflict: () => void
  clearConflict: () => void
  /**
   * Holds back saving and publishing for a reason shown above those buttons, or lets them go again with `null`. The
   * email editor sets one while it holds a block that cannot be stored yet. One set for an `account` goes when that
   * account leaves the post's targets.
   */
  setBlocker: (key: string, reason: string | null, account?: string) => void
  /** Every reason set now, in the order they were set; empty when nothing holds the draft back. */
  blockers: { key: string; reason: string }[]
  /** What a part of the composer kept under `key` with `keepDrafts`, if it is still there. */
  draftsFor: (key: string) => unknown
  /**
   * Keeps work that cannot be stored in the post yet above the part that holds it, so it outlives that part's
   * unmounting (a tab or accordion that closes); `null` forgets it. Never written to any storage.
   */
  keepDrafts: (key: string, kept: KeptDrafts | null) => void
}

/** Work a part of the composer keeps with `keepDrafts`. */
export interface KeptDrafts {
  value: unknown
  /** The target it belongs to: it goes, with the blocker of the same key, when the account leaves the post. */
  account?: string
  /**
   * Whether it still fits the draft, asked after every change to it (a reload, a conflict, an AI draft, an override
   * changed elsewhere); when it does not, it goes with the blocker of the same key. The part that keeps it updates it
   * before its own changes. Without it, it always fits.
   */
  fits?: (state: ComposerState) => boolean
}

const ComposerContext = createContext<ComposerValue | null>(null)

export function useComposer(): ComposerValue {
  const value = useContext(ComposerContext)
  if (!value) throw new Error('ComposerProvider missing')
  return value
}

function takeStoredDraft(postId: string | null): StoredDraft | null {
  try {
    const raw = sessionStorage.getItem(UNSAVED_DRAFT_KEY)
    if (raw === null) return null
    const parsed = JSON.parse(raw) as Partial<StoredDraft>
    // Kept for the workspace and the post it was written in: another one neither shows it nor throws it away.
    if (parsed.owner !== getActAs() || (parsed.postId ?? null) !== postId || typeof parsed.base?.text !== 'string') {
      return null
    }
    sessionStorage.removeItem(UNSAVED_DRAFT_KEY)
    return parsed as StoredDraft
  } catch {
    return null
  }
}

function storeDraft(owner: string | null, postId: string | null, base: BaseFields): void {
  try {
    // Text and fields only: never a media URL, and the media list is a list of IDs this tab can reload.
    const fields: StoredDraft['base'] = {
      text: base.text,
      link: base.link,
      tags: base.tags,
      disclose_ai_generated: base.disclose_ai_generated,
      campaign_id: base.campaign_id,
    }
    sessionStorage.setItem(UNSAVED_DRAFT_KEY, JSON.stringify({ owner, postId, base: fields } satisfies StoredDraft))
  } catch {
    // Storage blocked: the work is lost with the tab, as it would be without this convenience.
  }
}

interface Props {
  /** The post to edit, as loaded; absent for a post that is not saved yet. */
  initial?: TaggedPost
  /** Called once a new post has been created and everything else saved. */
  onCreated?: (id: string) => void
  children: ReactNode
}

/**
 * The draft being edited: the state (one reducer), the `ETag` of the post, dirty tracking, and the save
 * sequence. The AI panel and the email editor plug into `state` and `dispatch` without reaching further.
 */
export function ComposerProvider({ initial, onCreated, children }: Props) {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  const [first] = useState<ComposerState>(() =>
    initial ? reduce(emptyState(), { type: 'load', post: initial.post, etag: initial.etag }) : emptyState(),
  )
  const stateRef = useRef<ComposerState>(first)
  const [state, setState] = useState(first)
  const loadsRef = useRef(0)
  const keptRef = useRef(new Map<string, KeptDrafts>())
  const [blockerMap, setBlockerMap] = useState<Record<string, { reason: string; account?: string }>>({})
  const dropBlockers = useCallback((gone: (key: string, account: string | undefined) => boolean) => {
    setBlockerMap((now) => {
      const kept = Object.entries(now).filter(([key, b]) => !gone(key, b.account))
      return kept.length === Object.keys(now).length ? now : Object.fromEntries(kept)
    })
  }, [])
  const dispatch = useCallback(
    (action: ComposerAction) => {
      if (action.type === 'load') loadsRef.current += 1
      stateRef.current = reduce(stateRef.current, action)
      // An account taken off the post takes its kept work and what that held back with it.
      const targets = stateRef.current.targets
      const gone = (account: string | undefined) => account !== undefined && !targets.includes(account)
      for (const [key, kept] of keptRef.current) if (gone(kept.account)) keptRef.current.delete(key)
      dropBlockers((_key, account) => gone(account))
      // Kept work that no longer fits the draft (the server's version, an AI draft applied or undone, an override
      // changed elsewhere) goes, with what it held back.
      const stale = [...keptRef.current].filter(([, kept]) => kept.fits && !kept.fits(stateRef.current))
      for (const [key] of stale) keptRef.current.delete(key)
      if (stale.length > 0) dropBlockers((key) => stale.some(([k]) => k === key))
      setState(stateRef.current)
    },
    [dropBlockers],
  )
  const current = useCallback(() => stateRef.current, [])
  const loadCount = useCallback(() => loadsRef.current, [])
  const [saving, setSaving] = useState(false)
  const savingRef = useRef(false)
  const creatingRef = useRef(false)
  const [saveError, setSaveError] = useState<unknown>(null)
  const [conflict, setConflict] = useState<UnsavedSnapshot | null>(() => {
    const stored = takeStoredDraft(first.postId)
    return stored
      ? {
          base: changedFields({ ...stored.base, media: first.base.media }, first.base),
          targets: null,
          overrides: {},
          removed: [],
          generationId: null,
        }
      : null
  })
  const dirty = useMemo(() => isDirty(state), [state])
  const setBlocker = useCallback((key: string, reason: string | null, account?: string) => {
    setBlockerMap((now) => {
      if (reason === null) {
        return key in now ? Object.fromEntries(Object.entries(now).filter(([k]) => k !== key)) : now
      }
      return key in now && now[key].reason === reason && now[key].account === account
        ? now
        : { ...now, [key]: { reason, account } }
    })
  }, [])
  const blockers = useMemo(
    () => Object.entries(blockerMap).map(([key, b]) => ({ key, reason: b.reason })),
    [blockerMap],
  )
  const draftsFor = useCallback((key: string) => keptRef.current.get(key)?.value, [])
  const keepDrafts = useCallback((key: string, kept: KeptDrafts | null) => {
    if (kept === null) keptRef.current.delete(key)
    else keptRef.current.set(key, kept)
  }, [])

  const owner = useRef(getActAs())

  // A block the email editor holds back is unsaved work too, though the stored draft has not changed.
  const unsaved = dirty || blockers.length > 0
  useEffect(() => {
    setUnsavedWork(unsaved)
  }, [unsaved])
  useEffect(
    () => () => {
      setUnsavedWork(false)
    },
    [],
  )

  // The server can end the grant under the tab; nobody can be asked then, so the shared post is kept for the next visit.
  useEffect(
    () =>
      subscribeActAs(() => {
        if (hasUnsavedWork() && isDirty(stateRef.current))
          storeDraft(owner.current, stateRef.current.postId, stateRef.current.base)
        // The tab is leaving this workspace: what the switch navigates away from is not unsaved work to guard.
        setUnsavedWork(false)
      }),
    [],
  )

  const save = useCallback(async (): Promise<boolean> => {
    if (savingRef.current) return false
    savingRef.current = true
    setSaving(true)
    setSaveError(null)
    let last: TaggedPost | null = null
    let ok = false
    const first = stateRef.current
    const step = (post: PostDto, etag: string | null, part: 'base' | { account: string }) => {
      last = { post, etag }
      // The post is known from its first answer on, so a page that moves to its address finds it, whatever fails later.
      qc.setQueryData(key('posts', post.id), { post, etag })
      dispatch({ type: 'savedStep', post, etag, part, generationId: first.generationId })
    }
    try {
      if (first.postId === null) {
        const { base } = first
        const { data, etag } = await unwrapWithEtag(
          api.POST('/api/v1/posts', {
            body: {
              kind: 'post',
              text: base.text,
              link: base.link,
              tags: base.tags,
              media: base.media.map((m, position) => ({ media_id: m.media_id, position, alt_text: m.alt_text })),
              disclose_ai_generated: base.disclose_ai_generated,
              campaign_id: base.campaign_id,
              targets: first.targets,
              generation_id: first.generationId,
            },
          }),
        )
        step(data, etag, 'base')
      } else {
        const body = basePatch(first)
        if (Object.keys(body).length > 0) {
          const { data, etag } = await unwrapWithEtag(
            api.PATCH('/api/v1/posts/{id}', {
              params: { path: { id: first.postId } },
              headers: { 'If-Match': first.etag ?? '' },
              body,
            }),
          )
          step(data, etag, 'base')
        }
      }

      const id = stateRef.current.postId ?? ''
      const { put, remove } = changedOverrides(stateRef.current)
      for (const account of put) {
        const now = stateRef.current
        const override = now.overrides[account]
        const { data, etag } = await unwrapWithEtag(
          api.PUT('/api/v1/posts/{id}/overrides/{account_id}', {
            params: { path: { id, account_id: account } },
            headers: { 'If-Match': now.etag ?? '' },
            body: { patch: override.patch, options: override.options as never },
          }),
        )
        step(data, etag, { account })
      }
      for (const account of remove) {
        try {
          const { data, etag } = await unwrapWithEtag(
            api.DELETE('/api/v1/posts/{id}/overrides/{account_id}', {
              params: { path: { id, account_id: account } },
              headers: { 'If-Match': stateRef.current.etag ?? '' },
            }),
          )
          step(data, etag, { account })
        } catch (e) {
          // Taking a target off the post may already have removed its override.
          if (e instanceof ApiError && e.status === 404) dispatch({ type: 'overrideGone', account })
          else throw e
        }
      }

      const done = last as TaggedPost | null
      if (done) qc.setQueryData(key('posts', done.post.id), done)
      void qc.invalidateQueries({ queryKey: key('posts', 'list') })
      ok = true
    } catch (e) {
      if (e instanceof ApiError && e.code === 'version_conflict') {
        // Someone changed the post under us: keep everything unsaved, then show their version.
        const snapshot = snapshotOf(stateRef.current)
        try {
          const fresh = await unwrapWithEtag(
            api.GET('/api/v1/posts/{id}', { params: { path: { id: stateRef.current.postId ?? '' } } }),
          )
          setConflict(snapshot)
          dispatch({ type: 'load', post: fresh.data, etag: fresh.etag })
          qc.setQueryData(key('posts', fresh.data.id), { post: fresh.data, etag: fresh.etag })
        } catch (reload) {
          setSaveError(reload)
        }
      } else {
        setSaveError(e)
      }
    } finally {
      savingRef.current = false
      setSaving(false)
    }
    // The post exists from the first answer on: the address says so even when something after it failed.
    if (first.postId === null && stateRef.current.postId !== null) {
      creatingRef.current = true
      onCreated?.(stateRef.current.postId)
      setTimeout(() => {
        creatingRef.current = false
      }, 0)
    }
    return ok
  }, [api, dispatch, key, onCreated, qc])

  const reload = useCallback(
    async (opts?: { onlyIfClean?: boolean }) => {
      const now = stateRef.current
      if (now.postId === null || (opts?.onlyIfClean && isDirty(now))) return
      const fresh = await unwrapWithEtag(api.GET('/api/v1/posts/{id}', { params: { path: { id: now.postId } } }))
      if (opts?.onlyIfClean && isDirty(stateRef.current)) return
      dispatch({ type: 'load', post: fresh.data, etag: fresh.etag })
      qc.setQueryData(key('posts', fresh.data.id), { post: fresh.data, etag: fresh.etag })
    },
    [api, dispatch, key, qc],
  )
  const creating = useCallback(() => creatingRef.current, [])

  const value = useMemo<ComposerValue>(
    () => ({
      state,
      dispatch,
      current,
      loadCount,
      dirty,
      save,
      reload,
      creating,
      saving,
      saveError,
      conflict,
      reapplyConflict: () => {
        if (conflict) dispatch({ type: 'reapply', snapshot: conflict })
        setConflict(null)
      },
      clearConflict: () => {
        setConflict(null)
      },
      setBlocker,
      blockers,
      draftsFor,
      keepDrafts,
    }),
    [
      state,
      dispatch,
      current,
      loadCount,
      dirty,
      save,
      reload,
      creating,
      saving,
      saveError,
      conflict,
      setBlocker,
      blockers,
      draftsFor,
      keepDrafts,
    ],
  )
  return <ComposerContext.Provider value={value}>{children}</ComposerContext.Provider>
}
