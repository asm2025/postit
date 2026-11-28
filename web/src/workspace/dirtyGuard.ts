/**
 * One flag for "this tab holds work that a workspace switch would lose": the composer sets it while it has
 * unsaved changes, and the workspace switcher asks before switching while it is set. A module value, not
 * React state: the switcher and the composer are far apart in the tree.
 */
let dirty = false
const listeners = new Set<() => void>()

export function setUnsavedWork(value: boolean): void {
  if (dirty === value) return
  dirty = value
  listeners.forEach((fn) => {
    fn()
  })
}

export function hasUnsavedWork(): boolean {
  return dirty
}

export function subscribeUnsavedWork(fn: () => void): () => void {
  listeners.add(fn)
  return () => {
    listeners.delete(fn)
  }
}
