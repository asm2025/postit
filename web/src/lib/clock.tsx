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

/** Resolves after about `ms` on `clock`; rejects with the signal's reason if it aborts first. */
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
      Math.max(1, ms),
    )
    signal?.addEventListener('abort', onAbort, { once: true })
  })
}
