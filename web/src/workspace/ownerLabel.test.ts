import { ownerLabel, ownerTitle, type DelegationUser } from './ownerLabel'

const user = (id: string, display_name: string, email?: string | null): DelegationUser => ({
  id,
  display_name,
  status: 'active',
  email,
})

describe('ownerLabel', () => {
  const sam = user('1', 'Sam Lee', 'sam@shop.test')
  const twin = user('2', ' sam lee ', 'sam@cafe.test')
  const lena = user('3', 'Lena', 'lena@example.test')

  it('adds the email only when another owner has the same name, ignoring case and spaces', () => {
    expect(ownerLabel(sam, [sam, twin, lena])).toBe('Sam Lee (sam@shop.test)')
    expect(ownerLabel(lena, [sam, twin, lena])).toBe('Lena')
    // The same owner listed twice is not a clash.
    expect(ownerLabel(sam, [sam, sam])).toBe('Sam Lee')
  })

  it('keeps the name when the owner has no verified email', () => {
    expect(ownerLabel(user('4', 'Sam Lee', null), [sam])).toBe('Sam Lee')
  })

  it('the hover text is the email, or none', () => {
    expect(ownerTitle(sam)).toBe('sam@shop.test')
    expect(ownerTitle(user('5', 'X'))).toBeUndefined()
  })
})
