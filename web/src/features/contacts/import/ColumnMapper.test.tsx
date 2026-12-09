import { render, screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { useState } from 'react'
import { ColumnMapper } from './ColumnMapper'
import { guessColumnMap, type ColumnMap } from './columnMap'

describe('guessColumnMap', () => {
  it('mapper guesses email and names', () => {
    const map = guessColumnMap([
      'E-Mail',
      'First Name',
      'last_name',
      'Consent Source',
      'Consent Date',
      'Tags',
      'Language',
      'Plan',
    ])
    expect(map).toMatchObject({
      email: 'E-Mail',
      first_name: 'First Name',
      last_name: 'last_name',
      consent_source: 'Consent Source',
      consent_at: 'Consent Date',
      tags: 'Tags',
      locale: 'Language',
    })
    expect(map.fields ?? {}).toEqual({})
    expect(guessColumnMap(['email address', 'name']).email).toBe('email address')
    expect(guessColumnMap(['a', 'b']).email).toBe('')
  })
})

function Harness({ headers, initial }: { headers: string[]; initial?: ColumnMap }) {
  const [value, setValue] = useState<ColumnMap>(initial ?? { email: '', consent_source: '' })
  return (
    <>
      <ColumnMapper headers={headers} value={value} onChange={setValue} />
      <output data-testid="value">{JSON.stringify(value)}</output>
    </>
  )
}

describe('ColumnMapper', () => {
  it('mapper hints tags and consent date formats', () => {
    render(<Harness headers={['email', 'consent']} />)
    expect(screen.getByText(/separated by \|/)).toBeInTheDocument()
    expect(screen.getByText(/YYYY-MM-DD/)).toBeInTheDocument()
    expect(screen.getByText(/midnight UTC/)).toBeInTheDocument()
    expect(screen.getByText(/RFC 3339/)).toBeInTheDocument()
  })

  it('marks email and consent source as required and the rest optional', () => {
    render(<Harness headers={['email', 'consent']} />)
    expect(screen.getByRole('combobox', { name: /^Email/ })).toBeInTheDocument()
    expect(screen.getByRole('combobox', { name: /^Where they agreed/ })).toBeInTheDocument()
    for (const name of ['Consent date', 'First name', 'Last name', 'Language', 'Tags']) {
      expect(screen.getByRole('combobox', { name })).toBeInTheDocument()
    }
  })

  it('maps a header to a custom field and removes the row again', async () => {
    const user = userEvent.setup()
    render(<Harness headers={['email', 'consent', 'plan']} initial={{ email: 'email', consent_source: 'consent' }} />)
    await user.click(screen.getByRole('button', { name: 'Add a custom field' }))
    // The first header nothing else uses, named after itself.
    expect(screen.getByTestId('value')).toHaveTextContent('"fields":{"plan":"plan"}')
    expect(screen.getByRole('combobox', { name: 'Column for custom field 1' })).toHaveTextContent('plan')
    // Every header is used now.
    expect(screen.getByRole('button', { name: 'Add a custom field' })).toBeDisabled()
    const name = screen.getByRole('textbox', { name: 'Merge field name for custom field 1' })
    await user.clear(name)
    await user.type(name, 'tier')
    expect(screen.getByTestId('value')).toHaveTextContent('"fields":{"plan":"tier"}')
    await user.click(screen.getByRole('button', { name: 'Remove custom field 1' }))
    expect(screen.getByTestId('value')).not.toHaveTextContent('plan')
  })
})
