import { createdByLabel, type CreatedByContext } from './createdBy'

const ctx: CreatedByContext = {
  me: 'me',
  ownerId: 'owner',
  ownerName: 'Olive Owner',
  delegates: [{ id: 'dee', name: 'Dee Delegate' }],
}

describe('createdByLabel', () => {
  it('names you, the owner, a delegate, or someone', () => {
    expect(createdByLabel('me', ctx)).toEqual({ kind: 'you' })
    expect(createdByLabel('owner', ctx)).toEqual({ kind: 'named', name: 'Olive Owner' })
    expect(createdByLabel('dee', ctx)).toEqual({ kind: 'named', name: 'Dee Delegate' })
    expect(createdByLabel('stranger', ctx)).toEqual({ kind: 'someone' })
    expect(createdByLabel(null, ctx)).toEqual({ kind: 'someone' })
  })

  it('says "you" even in your own workspace, where you are the owner', () => {
    expect(createdByLabel('me', { ...ctx, ownerId: 'me', ownerName: 'Me Myself' })).toEqual({ kind: 'you' })
  })

  it('does not name an owner it has no name for', () => {
    expect(createdByLabel('owner', { ...ctx, ownerName: null })).toEqual({ kind: 'someone' })
  })
})
