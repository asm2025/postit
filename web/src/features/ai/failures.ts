import i18next from 'i18next'
import { ApiError, messageFor } from '@/api/errors'
import type { components } from '@/api/schema'

export type AiFailureReason = components['schemas']['AiFailureReasonDto']

// A `Record` over the generated union, so a reason the API adds fails the build here.
const REASONS: Record<AiFailureReason, true> = {
  key_rejected: true,
  model_not_found: true,
  rate_limited: true,
  no_credit: true,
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

/** The provider's own words an `ai_provider_failed` answer carries, when it gave any. */
export function providerMessageOf(error: unknown): string | undefined {
  return error instanceof ApiError && error.code === 'ai_provider_failed' ? error.providerMessage : undefined
}

/** The seconds a rate-limited answer asks the user to wait, the provider's or ours, when it says. */
export function waitOf(error: unknown): number | undefined {
  if (!(error instanceof ApiError)) return undefined
  return error.code === 'rate_limited' || problemReason(error) === 'rate_limited' ? error.retryAfter : undefined
}

/**
 * The sentence for any error an AI call can end with: a provider failure by its reason, our own
 * rate limit with the wait, a request timeout, and the generic message for the rest. `left` is how
 * many seconds of the wait remain; without it, the whole wait is named.
 */
export function aiErrorText(error: unknown, left = waitOf(error)): string {
  const reason = problemReason(error)
  if (reason !== null) return failureText(reason, { retryAfter: left })
  if (error instanceof ApiError) {
    if (error.code === 'rate_limited' && left !== undefined) {
      return i18next.t('limit.wait', { ns: 'ai', count: Math.ceil(left) })
    }
    if (error.code === 'request_timeout') return i18next.t('requestTimeout', { ns: 'ai' })
  }
  return messageFor(error)
}
