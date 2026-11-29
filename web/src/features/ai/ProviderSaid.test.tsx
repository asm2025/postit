import { render, screen } from '@testing-library/react'
import { ApiError } from '@/api/errors'
import { AiErrorText } from './ProviderSaid'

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

  it('renders nothing without an error', () => {
    const { container } = render(<AiErrorText error={null} />)
    expect(container).toBeEmptyDOMElement()
  })
})
