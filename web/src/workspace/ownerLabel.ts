import type { components } from '@/api/schema'

export type DelegationUser = components['schemas']['DelegationUserDto']

const key = (name: string) => name.trim().toLocaleLowerCase()

/**
 * `user`'s name as a person tells it apart from `others`: the display name, with the verified email after it when
 * another of `others` has the same name ("Sam Lee (sam@shop.test)"). Unique names stay as they are.
 */
export function ownerLabel(user: DelegationUser, others: readonly DelegationUser[]): string {
  const clash = others.some((o) => o.id !== user.id && key(o.display_name) === key(user.display_name))
  return clash && user.email ? `${user.display_name} (${user.email})` : user.display_name
}

/** The hover text for a user's name: their verified email, so any two names can be told apart. */
export const ownerTitle = (user: DelegationUser): string | undefined => user.email ?? undefined
