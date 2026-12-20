import { expect, it, vi } from 'vitest'
import { ApiError } from './errors'
import { createQueryClient } from './queryClient'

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
