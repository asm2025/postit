export interface CreatedByContext {
  /** The signed-in user. */
  me: string | null
  /** Whose workspace this is. */
  ownerId: string | null
  ownerName: string | null
  /** The people the owner gave access to, known only in the owner's own workspace. */
  delegates: readonly { id: string; name: string }[]
}

/** Who made a job: the caller, a person the page can name, or someone with access it cannot. */
export type CreatedBy = { kind: 'you' } | { kind: 'named'; name: string } | { kind: 'someone' }

/**
 * Who `id` is, as far as the page knows: "You" for the caller, the owner's name for the owner, a delegate's name
 * from the owner's own list of grants, and "someone with access" for anyone else. The server sends no names with
 * a job, and a delegate cannot list the other delegates, so this is as much as can honestly be said.
 */
export function createdByLabel(id: string | null | undefined, ctx: CreatedByContext): CreatedBy {
  if (!id) return { kind: 'someone' }
  if (id === ctx.me) return { kind: 'you' }
  if (id === ctx.ownerId && ctx.ownerName) return { kind: 'named', name: ctx.ownerName }
  const delegate = ctx.delegates.find((d) => d.id === id)
  if (delegate) return { kind: 'named', name: delegate.name }
  return { kind: 'someone' }
}
