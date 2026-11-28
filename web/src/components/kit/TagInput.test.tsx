import { render, screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { useState } from 'react'
import { TagInput } from './TagInput'

function Host({ initial = [], hashtags = false }: { initial?: string[]; hashtags?: boolean }) {
  const [value, setValue] = useState(initial)
  return <TagInput label="Tags" value={value} onChange={setValue} hashtags={hashtags} />
}

describe('TagInput', () => {
  it('adds on Enter and on a comma, and ignores a duplicate in any case', async () => {
    const user = userEvent.setup()
    render(<Host />)
    const field = screen.getByRole('textbox', { name: 'Tags' })

    await user.type(field, 'one{Enter}')
    await user.type(field, 'two,ONE,')

    expect(screen.getAllByRole('listitem').map((li) => li.textContent)).toEqual(['one', 'two'])
    expect(field).toHaveValue('')
  })

  it('strips a leading # for hashtags and shows it on the chip', async () => {
    const user = userEvent.setup()
    render(<Host hashtags />)

    await user.type(screen.getByRole('textbox', { name: 'Tags' }), '#sale{Enter}')

    expect(screen.getByText('#sale')).toBeInTheDocument()
  })

  it('removes a chip, and keeps each chip in its own direction', async () => {
    const user = userEvent.setup()
    render(<Host initial={['שלום']} />)

    expect(screen.getByText('שלום')).toHaveAttribute('dir', 'auto')
    await user.click(screen.getByRole('button', { name: 'Remove שלום' }))
    expect(screen.queryByText('שלום')).toBeNull()
  })

  it('adds what is typed when the field loses focus', async () => {
    const user = userEvent.setup()
    render(<Host />)

    await user.type(screen.getByRole('textbox', { name: 'Tags' }), 'late')
    await user.tab()

    expect(screen.getByText('late')).toBeInTheDocument()
  })
})
