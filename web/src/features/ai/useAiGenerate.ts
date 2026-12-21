import { useCallback, useEffect, useRef } from 'react'
import { useComposer } from '@/features/compose/ComposerProvider'
import { useGenerate, type GenerateInput, type Generation } from './queries'

/** What the server refuses, checked first so the user sees why Generate is off instead of a 422. */
export const PROMPT_MAX = 8000
export const TARGETS_MAX = 20
export const MEDIA_MAX = 10

/** Characters as the server counts them: code points, not UTF-16 units. */
export function charCount(text: string): number {
  return Array.from(text).length
}

export type RequestProblem =
  | { kind: 'promptRequired' }
  | { kind: 'promptTooLong'; over: number }
  | { kind: 'noTargets' }
  | { kind: 'tooManyTargets' }
  | { kind: 'tooManyMedia' }
  | { kind: 'linkInvalid' }
  | { kind: 'noProvider' }
  | { kind: 'noModel' }

/** The first rule a request would break, or null. The server's `422` stays the authority. */
export function requestProblem(input: {
  prompt: string
  targets: readonly string[]
  mediaIds: readonly string[]
  link: string | null
  providerId: string | null
  /** The chosen model, or the provider's default; empty when there is neither. */
  model: string
}): RequestProblem | null {
  const length = charCount(input.prompt)
  if (input.prompt.trim() === '') return { kind: 'promptRequired' }
  if (length > PROMPT_MAX) return { kind: 'promptTooLong', over: length - PROMPT_MAX }
  if (input.targets.length === 0) return { kind: 'noTargets' }
  if (input.targets.length > TARGETS_MAX) return { kind: 'tooManyTargets' }
  if (input.mediaIds.length > MEDIA_MAX) return { kind: 'tooManyMedia' }
  if (input.link !== null && input.link.trim() !== '') {
    try {
      new URL(input.link)
    } catch {
      return { kind: 'linkInvalid' }
    }
  }
  if (input.providerId === null) return { kind: 'noProvider' }
  if (input.model === '') return { kind: 'noModel' }
  return null
}

/**
 * Sends one generation for the composer and answers with its result, or null when there is none to
 * apply: the request failed (the error is on `error`, the draft untouched), one is already running,
 * the composer is gone, or the draft was replaced by the server's version while it ran.
 */
export function useAiGenerate() {
  const composer = useComposer()
  const mutation = useGenerate()
  const mounted = useRef(true)
  const running = useRef(false)
  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
    }
  }, [])
  const { loadCount } = composer
  const { mutateAsync } = mutation

  const generate = useCallback(
    async (input: GenerateInput): Promise<Generation | null> => {
      if (running.current) return null
      running.current = true
      const loads = loadCount()
      try {
        const result = await mutateAsync(input)
        return mounted.current && loadCount() === loads ? result : null
      } catch {
        return null
      } finally {
        running.current = false
      }
    },
    [mutateAsync, loadCount],
  )
  return { generate, pending: mutation.isPending, error: mutation.error, reset: mutation.reset }
}
