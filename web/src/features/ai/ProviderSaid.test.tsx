import { act, render, screen } from '@testing-library/react'
import { ApiError } from '@/api/errors'
import { ClockProvider, type Clock } from '@/lib/clock'
import { AiErrorText } from './ProviderSaid'

/** A clock the test moves by hand. */
function handClock() {
  let now = 1_000_000
  const ticks = new Set<() => void>()
  const clock: Clock = {
    now: () => now,
    subscribe(fn) {
      ticks.add(fn)
      return () => ticks.delete(fn)
    },
  }
  const pass = (seconds: number) => {
    act(() => {
      now += seconds * 1000
      ticks.forEach((fn) => {
        fn()
      })
    })
  }
  return { clock, pass }
}

describe('AiErrorText', () => {
  it('adds the provider message under the reason sentence', () => {
    const error = ApiError.from(502, {
      code: 'ai_provider_failed',
      detail: 'bad_request',
      provider_message: 'Your credit balance is too low.',
    })
    expect(error.providerMessage).toBe('Your credit balance is too low.')
    render(<AiErrorText error={error} />)
    expect(screen.getByRole('alert')).toHaveTextContent(
      'The provider could not accept this request. Try another model, or shorten the prompt.',
    )
    expect(screen.getByText('The provider said:', { exact: false })).toHaveTextContent(
      'The provider said: Your credit balance is too low.',
    )
  })

  it('shows only the sentence when the provider said nothing', () => {
    render(<AiErrorText error={ApiError.from(502, { code: 'ai_provider_failed', detail: 'unavailable' })} />)
    expect(screen.getByRole('alert')).toHaveTextContent('The provider is not available right now.')
    expect(screen.queryByText('The provider said:', { exact: false })).toBeNull()
  })

  it('ignores a provider message on any other error', () => {
    const error = ApiError.from(429, { code: 'rate_limited', provider_message: 'not ours' })
    render(<AiErrorText error={error} />)
    expect(screen.queryByText('not ours', { exact: false })).toBeNull()
  })

  it('a wait counts down, is announced once, and goes when it is over', () => {
    const { clock, pass } = handClock()
    const show = (error: ApiError) => (
      <ClockProvider clock={clock}>
        <AiErrorText error={error} />
      </ClockProvider>
    )
    const { rerender, container } = render(show(new ApiError(429, 'rate_limited', undefined, 30)))
    pass(12)
    expect(screen.getByText('You are using AI faster than allowed. Try again in 18 seconds.')).toBeInTheDocument()
    expect(screen.getByRole('alert')).toHaveTextContent('Try again in 30 seconds.')
    pass(18)
    expect(container).toBeEmptyDOMElement()
    // A second refusal starts its own wait.
    rerender(show(new ApiError(429, 'rate_limited', undefined, 10)))
    expect(screen.getByRole('alert')).toHaveTextContent('Try again in 10 seconds.')
  })

  it('renders nothing without an error', () => {
    const { container } = render(<AiErrorText error={null} />)
    expect(container).toBeEmptyDOMElement()
  })
})
