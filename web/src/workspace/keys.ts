import { useCallback } from 'react'
import { useWorkspace } from './context'

/**
 * First elements of the query keys whose data is the same in every workspace: the signed-in
 * user's own data and the admin's. Everything else belongs to one workspace and is keyed through
 * [`wsKey`], so switching never shows A's data in B. Extend this only for data that is the
 * same in every workspace.
 */
export const SELF_KEYS: ReadonlySet<string> = new Set([
  'me',
  'workspaces',
  'preferences',
  'push',
  'notifications',
  'platforms',
  'platformIcon',
  // The preset catalog is the server's, not a workspace's. Never add 'ai': this set matches only
  // the first key element, so it would let any bare ['ai', ...] key skip the workspace scope.
  'aiPresets',
  'users',
  'audit',
  'jobs',
  'admin',
])

/** A key inside one workspace: `owner` is the acting owner's ID, or null for the user's own. */
export function wsKey(owner: string | null, ...parts: unknown[]): readonly unknown[] {
  return ['ws', owner ?? 'own', ...parts]
}

/** `wsKey` bound to the active workspace. Every workspace-scoped query uses it. */
export function useWsKey(): (...parts: unknown[]) => readonly unknown[] {
  const { actAs } = useWorkspace()
  return useCallback((...parts: unknown[]) => wsKey(actAs, ...parts), [actAs])
}

/** The workspace-bound key builder a hook receives from [`useWsKey`]. */
export type WsKey = ReturnType<typeof useWsKey>
