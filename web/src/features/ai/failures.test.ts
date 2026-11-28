/// <reference types="node" />
import { readFileSync } from 'node:fs'
import path from 'node:path'
import { ApiError } from '@/api/errors'
import enAi from '@/i18n/en-US/ai.json'
import { failureText, problemReason } from './failures'

const spec = JSON.parse(readFileSync(path.join(import.meta.dirname, '../../../../backend/openapi.json'), 'utf8')) as {
  components: { schemas: { AiFailureReasonDto: { enum: string[] } } }
}
const reasons = spec.components.schemas.AiFailureReasonDto.enum as Parameters<typeof failureText>[0][]

describe('failure messages', () => {
  it('every failure reason has a sentence', () => {
    expect(reasons.length).toBeGreaterThan(0)
    for (const reason of reasons) {
      expect(Object.hasOwn(enAi.failure, reason), `ai.failure.${reason}`).toBe(true)
      const text = failureText(reason, {})
      expect(text.trim(), reason).not.toBe('')
      expect(text, reason).not.toContain('failure.')
    }
  })

  it('has no sentence for a reason the API does not send', () => {
    for (const key of Object.keys(enAi.failure)) {
      if (key.startsWith('rate_limited_wait')) continue
      expect(reasons, key).toContain(key)
    }
  })

  it('rate_limited names the wait', () => {
    expect(failureText('rate_limited', { retryAfter: 30 })).toContain('30 seconds')
    expect(failureText('rate_limited', { retryAfter: 1 })).toContain('1 second.')
    expect(failureText('rate_limited', {})).not.toMatch(/\d/)
  })

  it('problemReason reads the detail', () => {
    expect(problemReason(new ApiError(502, 'ai_provider_failed', 'key_rejected'))).toBe('key_rejected')
    expect(problemReason(new ApiError(502, 'ai_provider_failed', 'rate_limited', 12))).toBe('rate_limited')
  })

  it('problemReason is null for anything else', () => {
    expect(problemReason(new ApiError(502, 'ai_provider_failed', 'something new'))).toBeNull()
    expect(problemReason(new ApiError(502, 'ai_provider_failed'))).toBeNull()
    expect(problemReason(new ApiError(409, 'ai_provider_required', 'key_rejected'))).toBeNull()
    expect(problemReason(new Error('x'))).toBeNull()
  })
})
