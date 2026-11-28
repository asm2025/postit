import { act, renderHook } from '@testing-library/react'
import type { ReactNode } from 'react'
import { createTestClock } from '@/test/clock'
import { ClockProvider, useNow } from './clock'

describe('useNow', () => {
  it('ticks with the test clock', () => {
    const clock = createTestClock(1_000)
    const wrapper = ({ children }: { children: ReactNode }) => <ClockProvider clock={clock}>{children}</ClockProvider>
    const { result } = renderHook(() => useNow(15_000), { wrapper })
    expect(result.current).toBe(1_000)

    act(() => {
      clock.advance(10_000)
    })
    expect(result.current).toBe(1_000)

    act(() => {
      clock.advance(5_000)
    })
    expect(result.current).toBe(16_000)
  })

  it('stops ticking after unmount', () => {
    const clock = createTestClock(0)
    const wrapper = ({ children }: { children: ReactNode }) => <ClockProvider clock={clock}>{children}</ClockProvider>
    const { result, unmount } = renderHook(() => useNow(1_000), { wrapper })
    unmount()
    act(() => {
      clock.advance(5_000)
    })
    expect(result.current).toBe(0)
  })

  it('reads the system clock without a provider', () => {
    const { result } = renderHook(() => useNow(1_000))
    expect(Math.abs(result.current - Date.now())).toBeLessThan(5_000)
  })
})
