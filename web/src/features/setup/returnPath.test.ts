import { setReturnPath, takeReturnPath } from './returnPath'

afterEach(() => {
  sessionStorage.clear()
})

it('reads the stored path once and clears it', () => {
  setReturnPath('/setup')
  expect(sessionStorage.getItem('postit.returnPath')).toBe('/setup')
  expect(takeReturnPath()).toBe('/setup')
  expect(takeReturnPath()).toBeNull()
})

it('a stored return path other than /setup is ignored', () => {
  for (const bad of ['/queue', 'https://evil.example/setup', '//evil.example', '/setup/../x', '']) {
    sessionStorage.setItem('postit.returnPath', bad)
    expect(takeReturnPath()).toBeNull()
    expect(sessionStorage.getItem('postit.returnPath')).toBeNull()
  }
})

it('does not store a path outside the allow-list', () => {
  setReturnPath('/queue')
  expect(sessionStorage.getItem('postit.returnPath')).toBeNull()
})
