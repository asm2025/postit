import { render, screen } from '@testing-library/react'
import { aiModelFixture } from '@/test/aiFixtures'
import { ModelList } from './ModelList'

describe('ModelList', () => {
  it('model list separates other models and shows remote_error', () => {
    render(
      <ModelList
        list={{
          models: [
            aiModelFixture({ id: 'writer-1', source: 'config' }),
            aiModelFixture({ id: 'embed-1', kind: 'other', source: 'remote', images: false }),
            aiModelFixture({ id: 'writer-2', source: 'both', images: false }),
          ],
          remote_error: 'key_rejected',
          remote_message: 'Invalid x-api-key',
        }}
      />,
    )
    expect(
      screen.getByText('The provider refused the key. Check that it is copied whole and still active.'),
    ).toBeInTheDocument()
    expect(screen.getByText('The provider said:', { exact: false })).toHaveTextContent(
      'The provider said: Invalid x-api-key',
    )
    expect(screen.getByText('Showing the models from the settings only.')).toBeInTheDocument()
    const writing = screen.getByRole('list', { name: 'Models for writing' })
    expect(writing).toHaveTextContent('writer-1')
    expect(writing).toHaveTextContent('writer-2')
    expect(writing).not.toHaveTextContent('embed-1')
    const other = screen.getByRole('list', { name: 'Probably not for writing posts' })
    expect(other).toHaveTextContent('embed-1')
    expect(other).toHaveTextContent('From the provider')
  })

  it('names each model source and marks image support', () => {
    render(
      <ModelList
        list={{
          models: [
            aiModelFixture({ id: 'a', source: 'config', images: true }),
            aiModelFixture({ id: 'b', source: 'both', images: false }),
          ],
        }}
      />,
    )
    expect(screen.getByText('From settings')).toBeInTheDocument()
    expect(screen.getByText('Both')).toBeInTheDocument()
    expect(screen.getAllByText('Images')).toHaveLength(1)
    expect(screen.queryByText('Showing the models from the settings only.')).toBeNull()
    expect(screen.queryByRole('list', { name: 'Probably not for writing posts' })).toBeNull()
  })

  it('says so when there are no models', () => {
    render(<ModelList list={{ models: [] }} />)
    expect(screen.getByText('No models are set up yet.')).toBeInTheDocument()
  })

  it('keeps model IDs left-to-right in a right-to-left page', () => {
    document.documentElement.dir = 'rtl'
    render(<ModelList list={{ models: [aiModelFixture({ id: 'writer-1' })] }} />)
    expect(screen.getByText('writer-1')).toHaveAttribute('dir', 'ltr')
    document.documentElement.dir = 'ltr'
  })
})
