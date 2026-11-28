import { useQueryClient } from '@tanstack/react-query'
import { useCallback, useEffect, useRef, useState } from 'react'
import { useApi } from '@/api/ApiContext'
import { useClock } from '@/lib/clock'
import { getActAs, subscribeActAs } from '@/workspace/store'
import { wsKey } from '@/workspace/keys'
import { UploadStalled, uploadFile } from './upload'
import { dropUpload, findUpload } from './uploadStore'

export type UploadState = 'queued' | 'uploading' | 'stalled' | 'failed' | 'done'

export interface UploadItem {
  id: string
  file: File
  /** The workspace that was active when the file was added; its chunks only ever go there. */
  owner: string | null
  state: UploadState
  sent: number
  total: number
  error?: unknown
}

/** The upload in flight, and why it was stopped: a workspace switch keeps the session, a cancel removes it. */
class Running {
  readonly id: string
  readonly controller = new AbortController()
  reason: 'switch' | 'cancel' | null = null
  done: Promise<void> = Promise.resolve()

  constructor(id: string) {
    this.id = id
  }

  stop(reason: 'switch' | 'cancel', why: string) {
    this.reason = reason
    this.controller.abort(new DOMException(why, 'AbortError'))
  }
}

/**
 * The files being uploaded from this page, one at a time. A workspace switch stops the running
 * upload and parks everything of the old workspace as `stalled`: a chunk of workspace A is never
 * sent as workspace B. Parked items resume (`retry`) only once the tab is back in their workspace.
 */
export function useUploadQueue() {
  const api = useApi()
  const qc = useQueryClient()
  const clock = useClock()
  const [items, setItems] = useState<UploadItem[]>([])
  const itemsRef = useRef<UploadItem[]>([])
  const running = useRef<Running | null>(null)
  const [activeOwner, setActiveOwner] = useState<string | null>(getActAs)

  const update = useCallback((fn: (list: UploadItem[]) => UploadItem[]) => {
    itemsRef.current = fn(itemsRef.current)
    setItems(itemsRef.current)
  }, [])
  const patch = useCallback(
    (id: string, over: Partial<UploadItem>) => {
      update((list) => list.map((i) => (i.id === id ? { ...i, ...over } : i)))
    },
    [update],
  )

  const start = useCallback(
    (item: UploadItem) => {
      const run = new Running(item.id)
      running.current = run
      patch(item.id, { state: 'uploading', error: undefined })
      run.done = uploadFile(item.file, {
        api,
        owner: item.owner,
        signal: run.controller.signal,
        clock,
        onProgress: (sent, total) => {
          patch(item.id, { sent, total })
        },
      })
        .then(() => {
          patch(item.id, { state: 'done' })
          void qc.invalidateQueries({ queryKey: wsKey(item.owner, 'media') })
        })
        .catch((error: unknown) => {
          if (run.reason === 'cancel') return
          if (run.reason === 'switch' || error instanceof UploadStalled) patch(item.id, { state: 'stalled' })
          else patch(item.id, { state: 'failed', error })
        })
        .finally(() => {
          if (running.current === run) running.current = null
          // Wake the pump: the next queued item may start.
          update((list) => [...list])
        })
    },
    [api, clock, patch, qc, update],
  )

  // One at a time: the first queued item of the active workspace starts when nothing runs.
  useEffect(() => {
    if (running.current) return
    const next = items.find((i) => i.state === 'queued' && i.owner === getActAs())
    if (next) start(next)
  }, [items, start])

  useEffect(
    () =>
      subscribeActAs(() => {
        const owner = getActAs()
        setActiveOwner(owner)
        const current = running.current
        current?.stop('switch', 'workspace switched')
        update((list) =>
          list.map((i) =>
            i.owner !== owner && (i.state === 'queued' || i.state === 'uploading') ? { ...i, state: 'stalled' } : i,
          ),
        )
      }),
    [update],
  )

  useEffect(
    () => () => {
      running.current?.stop('switch', 'page left')
    },
    [],
  )

  const add = useCallback(
    (files: File[]) => {
      const owner = getActAs()
      update((list) => [
        ...list,
        ...files.map((file) => ({
          id: crypto.randomUUID(),
          file,
          owner,
          state: 'queued' as const,
          sent: 0,
          total: file.size,
        })),
      ])
    },
    [update],
  )

  const retry = useCallback(
    (id: string) => {
      const item = itemsRef.current.find((i) => i.id === id)
      // Another workspace's file is never sent from this one.
      if (!item) return
      if (item.owner !== getActAs()) return
      if (item.state === 'stalled' || item.state === 'failed') patch(id, { state: 'queued', error: undefined })
    },
    [patch],
  )

  const cancel = useCallback(
    async (id: string) => {
      const item = itemsRef.current.find((i) => i.id === id)
      if (!item) return
      const current = running.current?.id === id ? running.current : null
      if (current) {
        current.stop('cancel', 'canceled')
        await current.done
      }
      update((list) => list.filter((i) => i.id !== id))
      const stored = findUpload(item.owner, item.file)
      // The open media row goes with the session; only from the workspace it belongs to.
      if (stored && item.owner === getActAs()) {
        await api.DELETE('/api/v1/media/{id}', { params: { path: { id: stored.sessionId } } }).catch(() => undefined)
        dropUpload(stored.sessionId)
        void qc.invalidateQueries({ queryKey: wsKey(item.owner, 'media') })
      }
    },
    [api, qc, update],
  )

  return { items, add, retry, cancel, activeOwner }
}
