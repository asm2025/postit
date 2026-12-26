import i18next from 'i18next'
import type { components } from '@/api/schema'
import type { AgentMessage } from '@/i18n/agentText'
import enCommon from '@/i18n/en-US/common.json'

/** One rule a request broke: the code to translate, its parameters, and where (`options.<field>`). */
export interface ProblemViolation {
  code: string
  params?: Record<string, unknown>
  path?: string | null
}

/** An agent's own message: a stable key and its English text. */
export type ProblemMessage = AgentMessage

function problemMessage(value: unknown): ProblemMessage | undefined {
  if (value && typeof value === 'object') {
    const m = value as { key?: unknown; en?: unknown }
    if (typeof m.key === 'string' && typeof m.en === 'string') return { key: m.key, en: m.en }
  }
  return undefined
}

export class ApiError extends Error {
  readonly status: number
  readonly code: string
  readonly detail?: string
  readonly retryAfter?: number
  /** Every rule a `validation_failed` answer says the request broke. */
  readonly violations: ProblemViolation[]
  /** The field a `credentials_invalid` (or similar) answer points at. */
  readonly field?: string
  /** An `ai_provider_failed` answer's `provider_message`: the provider's own words. */
  readonly providerMessage?: string
  /** A `payload_too_large` answer's `max_bytes`: the most the route takes. */
  readonly maxBytes?: number
  /** A `contact_limit_exceeded` answer's `limit`: the owner's contacts cap. */
  readonly limit?: number
  /** The answer's `reason`: a cause the code alone does not name, such as `account_disconnected`. */
  readonly reason?: string
  /** An agent's own message, such as a `credentials_invalid` answer's reason for refusing. */
  readonly agentMessage?: ProblemMessage
  /** A `smaller_copies_not_confirmed` answer's fresh check. */
  readonly check?: components['schemas']['ValidationDto']

  constructor(
    status: number,
    code: string,
    detail?: string,
    retryAfter?: number,
    extra: {
      violations?: ProblemViolation[]
      field?: string
      providerMessage?: string
      maxBytes?: number
      limit?: number
      reason?: string
      agentMessage?: ProblemMessage
      check?: components['schemas']['ValidationDto']
    } = {},
  ) {
    super(detail ?? code)
    this.name = 'ApiError'
    this.status = status
    this.code = code
    this.detail = detail
    this.retryAfter = retryAfter
    this.violations = extra.violations ?? []
    this.field = extra.field
    this.providerMessage = extra.providerMessage
    this.maxBytes = extra.maxBytes
    this.limit = extra.limit
    this.reason = extra.reason
    this.agentMessage = extra.agentMessage
    this.check = extra.check
  }

  static from(status: number, body: unknown, retryAfter?: number): ApiError {
    if (body && typeof body === 'object') {
      const b = body as {
        code?: unknown
        detail?: unknown
        violations?: unknown
        field?: unknown
        provider_message?: unknown
        max_bytes?: unknown
        limit?: unknown
        reason?: unknown
        message?: unknown
        check?: unknown
      }
      const code = typeof b.code === 'string' ? b.code : 'unknown'
      const detail = typeof b.detail === 'string' ? b.detail : undefined
      const violations = Array.isArray(b.violations)
        ? (b.violations as unknown[]).filter(
            (v): v is ProblemViolation =>
              typeof v === 'object' && v !== null && typeof (v as { code?: unknown }).code === 'string',
          )
        : []
      return new ApiError(status, code, detail, retryAfter, {
        violations,
        field: typeof b.field === 'string' ? b.field : undefined,
        providerMessage: typeof b.provider_message === 'string' ? b.provider_message : undefined,
        maxBytes: typeof b.max_bytes === 'number' ? b.max_bytes : undefined,
        limit: typeof b.limit === 'number' ? b.limit : undefined,
        reason: typeof b.reason === 'string' ? b.reason : undefined,
        agentMessage: problemMessage(b.message),
        check: b.check && typeof b.check === 'object' ? (b.check as components['schemas']['ValidationDto']) : undefined,
      })
    }
    return new ApiError(status, 'unknown', undefined, retryAfter)
  }
}

/** A translated message for the error; never the English `detail`, which is for developers. */
export function messageFor(error: unknown): string {
  const known = error instanceof ApiError && Object.hasOwn(enCommon.errors, error.code)
  const code = known ? (error.code as keyof typeof enCommon.errors) : 'generic'
  return i18next.t(`errors.${code}`)
}
