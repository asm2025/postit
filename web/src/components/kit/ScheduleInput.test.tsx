import { render, screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { useState } from 'react'
import { vi } from 'vitest'
import { resolveAmbiguous, ScheduleInput, scheduleInstant, toScheduleInput, type ScheduleValue } from './ScheduleInput'

describe('toScheduleInput and resolveAmbiguous', () => {
  it('sends a local time with its zone, seconds always present', () => {
    expect(toScheduleInput({ local: '2036-06-01T09:30', zone: 'Europe/Paris' })).toEqual({
      local: '2036-06-01T09:30:00',
      zone: 'Europe/Paris',
    })
    expect(toScheduleInput({ local: '2036-06-01T09:30:15', zone: 'UTC' })).toEqual({
      local: '2036-06-01T09:30:15',
      zone: 'UTC',
    })
  })

  it('builds an RFC 3339 instant from a local time with or without seconds', () => {
    expect(resolveAmbiguous('2036-10-26T02:30', '+02:00')).toEqual({ instant: '2036-10-26T02:30:00+02:00' })
    expect(resolveAmbiguous('2036-10-26T02:30:00', '+01:00')).toEqual({ instant: '2036-10-26T02:30:00+01:00' })
    expect(toScheduleInput(resolveAmbiguous('2036-10-26T02:30', '+02:00'))).toBe('2036-10-26T02:30:00+02:00')
  })
})

function Host({ onChange, zone = 'Europe/Paris' }: { onChange: (v: ScheduleValue | null) => void; zone?: string }) {
  const [value, setValue] = useState<ScheduleValue | null>(null)
  return (
    <ScheduleInput
      value={value}
      zone={zone}
      onChange={(v) => {
        setValue(v)
        onChange(v)
      }}
    />
  )
}

describe.each(['ltr', 'rtl'] as const)('ScheduleInput (%s)', (dir) => {
  beforeEach(() => {
    document.documentElement.dir = dir
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
  })

  it('emits local with seconds and the zone once both fields are filled', async () => {
    const onChange = vi.fn()
    const user = userEvent.setup()
    render(<Host onChange={onChange} />)

    await user.type(screen.getByLabelText('Date'), '2036-06-01')
    expect(onChange).toHaveBeenLastCalledWith(null)
    await user.type(screen.getByLabelText('Time'), '09:30')

    expect(onChange).toHaveBeenLastCalledWith({ local: '2036-06-01T09:30:00', zone: 'Europe/Paris' })
  })

  it('reading order keeps the date before the time and each field left to right', () => {
    render(<Host onChange={() => undefined} />)

    const date = screen.getByLabelText('Date')
    const time = screen.getByLabelText('Time')
    expect(date.compareDocumentPosition(time) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    expect(date).toHaveAttribute('dir', 'ltr')
    expect(time).toHaveAttribute('dir', 'ltr')
  })

  it('shows the wall clock of an instant it was given', () => {
    render(
      <ScheduleInput value={{ instant: '2036-10-26T02:30:00+02:00' }} zone="Europe/Paris" onChange={() => undefined} />,
    )

    expect(screen.getByLabelText('Date')).toHaveValue('2036-10-26')
    expect(screen.getByLabelText('Time')).toHaveValue('02:30')
  })

  it('does not offer days before min in the zone', () => {
    render(
      <ScheduleInput
        value={null}
        zone="Pacific/Auckland"
        min={Date.parse('2036-06-01T20:00:00Z')}
        onChange={() => undefined}
      />,
    )

    // 20:00 UTC is already the next morning in Auckland.
    expect(screen.getByLabelText('Date')).toHaveAttribute('min', '2036-06-02')
  })
})

describe('scheduleInstant', () => {
  it('reads a wall-clock time in its zone', () => {
    expect(scheduleInstant({ local: '2036-06-01T12:00:00', zone: 'UTC' })).toBe(Date.parse('2036-06-01T12:00:00Z'))
    expect(scheduleInstant({ local: '2036-06-01T12:00', zone: 'Europe/Paris' })).toBe(
      Date.parse('2036-06-01T10:00:00Z'),
    )
    expect(scheduleInstant({ local: '2036-01-15T09:30:00', zone: 'America/New_York' })).toBe(
      Date.parse('2036-01-15T14:30:00Z'),
    )
  })

  it('reads an instant, and nothing from a missing or half-filled value', () => {
    expect(scheduleInstant({ instant: '2036-10-26T02:30:00+02:00' })).toBe(Date.parse('2036-10-26T00:30:00Z'))
    expect(scheduleInstant(null)).toBeNull()
    expect(scheduleInstant({ local: '2036-06-01', zone: 'UTC' })).toBeNull()
  })
})
