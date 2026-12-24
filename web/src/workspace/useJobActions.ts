import { useWorkspace } from './context'
import { useAccess } from './useAccess'

/**
 * Whether the caller may act on a job as a whole. A job is acted on as a whole, and the server shows a limited
 * delegate only its own deliveries of it: they cannot tell whether the rest is theirs, so whole-job actions are
 * for people who reach every account.
 */
export function useCanActOnJob(): boolean {
  const access = useAccess()
  const workspace = useWorkspace()
  return access.atLeast('publish') && (access.own || workspace.current?.all_accounts === true)
}
