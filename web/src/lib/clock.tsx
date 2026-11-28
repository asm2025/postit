import { createContext, useContext, useEffect, useState, type ReactNode } from 'react'

/** A source of time that tests can replace, so a timer-driven screen needs no fake timers. */
export interface Clock {
  now(): number
  /** Calls `fn` about every `intervalMs` until the returned function is called. */
  subscribe(fn: () => void, intervalMs: number): () => void
}

export const systemClock: Clock = {
  now: () => Date.now(),
  subscribe(fn, intervalMs) {
    const timer = setInterval(fn, intervalMs)
    return () => {
      clearInterval(timer)
    }
  },
}

const ClockContext = createContext<Clock>(systemClock)

export function ClockProvider({ clock, children }: { clock: Clock; children: ReactNode }) {
  return <ClockContext.Provider value={clock}>{children}</ClockContext.Provider>
}

/** The clock in force: the provided one, else the system's. */
export function useClock(): Clock {
  return useContext(ClockContext)
}

/** The current time in ms, re-read about every `intervalMs` while the component is mounted. */
export function useNow(intervalMs: number): number {
  const clock = useClock()
  const [now, setNow] = useState(() => clock.now())
  useEffect(() => {
    return clock.subscribe(() => {
      setNow(clock.now())
    }, intervalMs)
  }, [clock, intervalMs])
  return now
}

function abortReason(signal: AbortSignal | undefined): Error {
  return signal?.reason instanceof Error ? signal.reason : new DOMException('Aborted', 'AbortError')
}

/** The longest delay a browser timer takes (about 24.8 days); a longer one fires at once. */
const MAX_TIMER_MS = 2 ** 31 - 1

/**
 * Resolves after about `ms` on `clock`, or after the longest a timer can count if that is less, so a caller that
 * waits for a far-off time wakes early and asks again instead of spinning; rejects with the signal's reason if it aborts first. */
export function sleep(clock: Clock, ms: number, signal?: AbortSignal): Promise<void> {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(abortReason(signal))
      return
    }
    const onAbort = () => {
      stop()
      reject(abortReason(signal))
    }
    const stop = clock.subscribe(
      () => {
        stop()
        signal?.removeEventListener('abort', onAbort)
        resolve()
      },
      Math.min(MAX_TIMER_MS, Math.max(1, ms)),
    )
    signal?.addEventListener('abort', onAbort, { once: true })
  })
}
