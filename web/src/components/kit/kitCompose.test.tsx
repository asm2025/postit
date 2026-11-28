import { act, render, screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { useState } from 'react'
import { vi } from 'vitest'
import { ColorSwatchPicker } from './ColorSwatchPicker'
import { TextCounter } from './TextCounter'

describe.each(['ltr', 'rtl'] as const)('TextCounter (%s)', (dir) => {
  beforeEach(() => {
    document.documentElement.dir = dir
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
  })

  it('stays calm up to 90% of the limit, warns past it, and flags past the limit', () => {
    const { rerender } = render(<TextCounter count={250} max={280} />)
    expect(screen.getByText('250 / 280')).toHaveAttribute('data-level', 'ok')
    rerender(<TextCounter count={253} max={280} />)
    expect(screen.getByText('253 / 280')).toHaveAttribute('data-level', 'warning')
    rerender(<TextCounter count={281} max={280} />)
    expect(screen.getByText('281 / 280')).toHaveAttribute('data-level', 'danger')
  })

  it('is announced politely and reads left to right', () => {
    render(<TextCounter count={1} max={10} />)
    const counter = screen.getByText('1 / 10')
    expect(counter).toHaveAttribute('aria-live', 'polite')
    expect(counter).toHaveAttribute('dir', 'ltr')
  })
})

function Picker({ onChange }: { onChange: (v: string | null) => void }) {
  const [value, setValue] = useState<string | null>(null)
  return (
    <ColorSwatchPicker
      label="Color"
      value={value}
      onChange={(v) => {
        setValue(v)
        onChange(v)
      }}
    />
  )
}

describe.each(['ltr', 'rtl'] as const)('ColorSwatchPicker (%s)', (dir) => {
  beforeEach(() => {
    document.documentElement.dir = dir
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
  })

  it('picks a swatch by keyboard and can go back to none', async () => {
    const onChange = vi.fn()
    const user = userEvent.setup()
    render(<Picker onChange={onChange} />)

    expect(screen.getByRole('radio', { name: 'None' })).toBeChecked()
    act(() => {
      screen.getByRole('radio', { name: 'Blue' }).focus()
    })
    await user.keyboard(' ')
    expect(onChange).toHaveBeenLastCalledWith('#0091FF')
    expect(screen.getByRole('radio', { name: 'Blue' })).toBeChecked()

    await user.click(screen.getByRole('radio', { name: 'None' }))
    expect(onChange).toHaveBeenLastCalledWith(null)
  })

  it('names the group and offers eight swatches plus none', () => {
    render(<Picker onChange={() => undefined} />)

    expect(screen.getByRole('radiogroup', { name: 'Color' })).toBeInTheDocument()
    expect(screen.getAllByRole('radio')).toHaveLength(9)
  })
})
