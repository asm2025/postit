import type { Preferences } from '@/features/me/usePreferences'
import type { BrandProfile } from '@/features/brand/queries'

export type ChecklistId = 'language' | 'brand' | 'account' | 'ai'

export interface ChecklistItem {
  id: ChecklistId
  done: boolean
  to: string
}

export interface ChecklistContext {
  prefs: Preferences
  brand: BrandProfile
  /** How many accounts are connected (not disconnected). */
  accounts: number
  /** How many AI providers exist; `null` while the server has no AI, which leaves the item out. */
  providers: number | null
}

/**
 * The first-run items, in order. The stored zone cannot tell "saved" from "default", so the language item is done
 * once setup is finished or the zone is not the default.
 */
export function checklistItems({ prefs, brand, accounts, providers }: ChecklistContext): ChecklistItem[] {
  const items: ChecklistItem[] = [
    { id: 'language', done: prefs.setup_completed_at != null || prefs.timezone !== 'UTC', to: '/profile' },
    { id: 'brand', done: brand.id != null, to: '/brand' },
    { id: 'account', done: accounts > 0, to: '/accounts/connect' },
  ]
  if (providers !== null) items.push({ id: 'ai', done: providers > 0, to: '/ai/new' })
  return items
}
