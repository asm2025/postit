import { postHeadline } from './postHeadline'

it('is the first line of the text', () => {
  expect(postHeadline('Launch day\nsecond line', 'No text')).toBe('Launch day')
})

it('is the whole text when it has no newline', () => {
  expect(postHeadline('One line only', 'No text')).toBe('One line only')
})

it('is the fallback when the first line is empty', () => {
  expect(postHeadline('', 'No text')).toBe('No text')
  expect(postHeadline('\nbody under a blank line', 'No text')).toBe('No text')
})
