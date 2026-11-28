import { dropUpload, findUpload, saveUpload, storedSessions, UPLOADS_KEY, type StoredUpload } from './uploadStore'

const entry = (over: Partial<StoredUpload> = {}): StoredUpload => ({
  sessionId: 's1',
  owner: null,
  name: 'a.png',
  size: 10,
  lastModified: 111,
  chunkMax: 4,
  expiresAt: null,
  ...over,
})
const file = (name = 'a.png', size = 10, lastModified = 111) => new File([new Uint8Array(size)], name, { lastModified })

afterEach(() => {
  sessionStorage.clear()
})

describe('uploadStore', () => {
  it('finds a session by owner, name, size, and last-modified', () => {
    saveUpload(entry())
    expect(findUpload(null, file())?.sessionId).toBe('s1')
    expect(findUpload(null, file('b.png'))).toBeNull()
    expect(findUpload(null, file('a.png', 11))).toBeNull()
    expect(findUpload(null, file('a.png', 10, 112))).toBeNull()
    expect(findUpload('someone', file())).toBeNull()
  })

  it('lists the sessions of one owner', () => {
    saveUpload(entry())
    saveUpload(entry({ sessionId: 's2', owner: 'o1', name: 'b.png' }))
    expect(storedSessions(null).map((u) => u.sessionId)).toEqual(['s1'])
    expect(storedSessions('o1').map((u) => u.sessionId)).toEqual(['s2'])
  })

  it('drops an entry', () => {
    saveUpload(entry())
    dropUpload('s1')
    expect(storedSessions(null)).toEqual([])
  })

  it('drops entries past their expiry on read and keeps ones with none', () => {
    saveUpload(entry({ sessionId: 'old', expiresAt: 1_000 }))
    saveUpload(entry({ sessionId: 'open', name: 'b.png', expiresAt: null }))
    saveUpload(entry({ sessionId: 'fresh', name: 'c.png', expiresAt: 9_000 }))
    expect(
      storedSessions(null, 5_000)
        .map((u) => u.sessionId)
        .sort(),
    ).toEqual(['fresh', 'open'])
    expect(sessionStorage.getItem(UPLOADS_KEY)).not.toContain('old')
  })

  it('falls back to memory when storage throws', () => {
    const spy = vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new Error('blocked')
    })
    saveUpload(entry({ sessionId: 'mem' }))
    spy.mockRestore()
    vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
      throw new Error('blocked')
    })
    expect(findUpload(null, file())?.sessionId).toBe('mem')
    vi.restoreAllMocks()
    dropUpload('mem')
  })

  it('never writes to localStorage', () => {
    const spy = vi.spyOn(Storage.prototype, 'setItem')
    saveUpload(entry())
    expect(spy.mock.instances.every((i) => i === sessionStorage)).toBe(true)
    expect(localStorage.getItem(UPLOADS_KEY)).toBeNull()
  })
})
