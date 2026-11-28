/**
 * The resumable uploads this tab started, so a reload can continue them. `sessionStorage` only: a
 * session ID is a bearer for one upload and must not outlive the tab or reach another one.
 */
export const UPLOADS_KEY = 'postit.uploads'

export interface StoredUpload {
  /** The upload session's ID, which is also the media asset's ID. */
  sessionId: string
  /** The workspace the upload belongs to: the owner it was started for, or null for the user's own. */
  owner: string | null
  name: string
  size: number
  lastModified: number
  /** The largest chunk the session accepts; `HEAD` does not say, so a resume needs it stored. */
  chunkMax: number
  /** Epoch ms from the session's `expires_at`; null when the server gave none. */
  expiresAt: number | null
}

// Kept beside sessionStorage so a browser that blocks storage still resumes within the page.
const memory = new Map<string, StoredUpload>()
// Set once a write fails, so reads trust the memory copy until storage takes a write again.
let blocked = false

function readAll(now: number): StoredUpload[] {
  let list: StoredUpload[] = []
  try {
    const raw = blocked ? null : sessionStorage.getItem(UPLOADS_KEY)
    if (blocked) {
      list = [...memory.values()]
    } else if (raw !== null) {
      const parsed: unknown = JSON.parse(raw)
      if (Array.isArray(parsed)) list = parsed.filter(isStored)
    }
  } catch {
    list = [...memory.values()]
  }
  const live = list.filter((u) => u.expiresAt === null || u.expiresAt > now)
  if (live.length !== list.length) writeAll(live)
  return live
}

function writeAll(list: StoredUpload[]): void {
  memory.clear()
  for (const u of list) memory.set(u.sessionId, u)
  try {
    if (list.length === 0) sessionStorage.removeItem(UPLOADS_KEY)
    else sessionStorage.setItem(UPLOADS_KEY, JSON.stringify(list))
    blocked = false
  } catch {
    // Storage blocked: the in-memory copy carries the page.
    blocked = true
  }
}

function isStored(value: unknown): value is StoredUpload {
  if (typeof value !== 'object' || value === null) return false
  const u = value as Partial<StoredUpload>
  return (
    typeof u.sessionId === 'string' &&
    (u.owner === null || typeof u.owner === 'string') &&
    typeof u.name === 'string' &&
    typeof u.size === 'number' &&
    typeof u.lastModified === 'number' &&
    typeof u.chunkMax === 'number' &&
    (u.expiresAt === null || typeof u.expiresAt === 'number')
  )
}

export function saveUpload(upload: StoredUpload, now: number = Date.now()): void {
  writeAll([...readAll(now).filter((u) => u.sessionId !== upload.sessionId), upload])
}

/** The stored session for this very file in this workspace: same name, size, and last-modified. */
export function findUpload(owner: string | null, file: File, now: number = Date.now()): StoredUpload | null {
  return (
    readAll(now).find(
      (u) => u.owner === owner && u.name === file.name && u.size === file.size && u.lastModified === file.lastModified,
    ) ?? null
  )
}

/** Every session this tab holds for `owner`, for the grid's "pick the same file" hint. */
export function storedSessions(owner: string | null, now: number = Date.now()): StoredUpload[] {
  return readAll(now).filter((u) => u.owner === owner)
}

export function dropUpload(sessionId: string): void {
  writeAll(readAll(Date.now()).filter((u) => u.sessionId !== sessionId))
}
