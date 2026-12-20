import { expect, it, vi } from 'vitest'
import { ApiError } from './errors'
import { createQueryClient, retryRateLimited } from './queryClient'

it('a rate-limited query waits for Retry-After and tries again', async () => {
  vi.useFakeTimers()
  try {
    const client = createQueryClient()
    let calls = 0
    const load = () => {
      calls += 1
      return calls === 1 ? Promise.reject(new ApiError(429, 'rate_limited', undefined, 2)) : Promise.resolve('ok')
    }
    const result = client.query({ queryKey: ['thing'], queryFn: load })
    await vi.advanceTimersByTimeAsync(1_900)
    expect(calls).toBe(1)
    await vi.advanceTimersByTimeAsync(200)
    await expect(result).resolves.toBe('ok')
    expect(calls).toBe(2)
  } finally {
    vi.useRealTimers()
  }
})

it('a query that opts out of retries still waits out a rate limit, and nothing else', () => {
  expect(retryRateLimited(0, new ApiError(429, 'rate_limited', undefined, 1))).toBe(true)
  expect(retryRateLimited(2, new ApiError(429, 'rate_limited', undefined, 1))).toBe(false)
  expect(retryRateLimited(0, new ApiError(500, 'internal'))).toBe(false)
  expect(retryRateLimited(0, new ApiError(404, 'not_found'))).toBe(false)
})

it('other client errors are not retried', async () => {
  const client = createQueryClient()
  let calls = 0
  const load = () => {
    calls += 1
    return Promise.reject(new ApiError(404, 'not_found'))
  }
  await expect(client.query({ queryKey: ['gone'], queryFn: load })).rejects.toBeInstanceOf(ApiError)
  expect(calls).toBe(1)
})
