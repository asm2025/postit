import type { Clock } from '@/lib/clock'

export interface TestClock extends Clock {
  /** Moves time forward and ticks every subscriber whose interval has elapsed since its last tick. */
  advance(ms: number): void
  /** How many subscribers are waiting, so a test can tell a timer was set before it advances. */
  pending(): number
}

export function createTestClock(start: number): TestClock {
  let current = start
  const subs = new Set<{ fn: () => void; intervalMs: number; last: number }>()
  return {
    now: () => current,
    subscribe(fn, intervalMs) {
      const sub = { fn, intervalMs, last: current }
      subs.add(sub)
      return () => {
        subs.delete(sub)
      }
    },
    pending: () => subs.size,
    advance(ms) {
      current += ms
      for (const sub of [...subs]) {
        if (subs.has(sub) && current - sub.last >= sub.intervalMs) {
          sub.last = current
          sub.fn()
        }
      }
    },
  }
}
