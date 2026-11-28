import i18next from 'i18next'
import { ApiError } from '@/api/errors'
import type { components } from '@/api/schema'

export type AiFailureReason = components['schemas']['AiFailureReasonDto']

// A `Record` over the generated union, so a reason the API adds fails the build here.
const REASONS: Record<AiFailureReason, true> = {
  key_rejected: true,
  model_not_found: true,
  rate_limited: true,
  bad_request: true,
  unavailable: true,
  timeout: true,
  address_refused: true,
  invalid_response: true,
  invalid_output: true,
}

function isReason(value: string): value is AiFailureReason {
  return Object.hasOwn(REASONS, value)
}

/** One sentence for why a provider call failed: what happened and what to do next. */
export function failureText(reason: AiFailureReason, ctx: { retryAfter?: number }): string {
  if (reason === 'rate_limited' && ctx.retryAfter !== undefined) {
    return i18next.t('failure.rate_limited_wait', { ns: 'ai', count: Math.ceil(ctx.retryAfter) })
  }
  return i18next.t(`failure.${reason}`, { ns: 'ai' })
}

/** The reason an `ai_provider_failed` answer carries in its `detail`, or null for any other error. */
export function problemReason(error: unknown): AiFailureReason | null {
  if (!(error instanceof ApiError) || error.code !== 'ai_provider_failed') return null
  return error.detail !== undefined && isReason(error.detail) ? error.detail : null
}
