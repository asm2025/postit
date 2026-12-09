import { useAccounts } from '@/features/accounts/queries'
import { useAiAvailable, useAiProviders } from '@/features/ai/queries'
import { useBrandProfile } from '@/features/brand/queries'
import { usePreferences } from '@/features/me/usePreferences'
import { checklistItems, type ChecklistItem } from './checklist'
import type { BrandProfile } from '@/features/brand/queries'
import type { Preferences } from '@/features/me/usePreferences'

export type SetupData =
  | { status: 'loading' }
  | { status: 'error'; error: unknown }
  | { status: 'ready'; prefs: Preferences; brand: BrandProfile; items: ChecklistItem[] }

/**
 * What the wizard and the checklist show. The AI item waits while the server's AI answer is unknown and is left out
 * when the server has none, so nothing here asks again.
 */
export function useSetupData(): SetupData {
  const prefs = usePreferences()
  const brand = useBrandProfile()
  const accounts = useAccounts({ page: 1, pageSize: 1 })
  const available = useAiAvailable()
  const providers = useAiProviders(available === true)
  const failed = [prefs, brand, accounts].find((q) => q.isError)
  if (failed) return { status: 'error', error: failed.error }
  if (!prefs.data || !brand.data || !accounts.data || available === undefined) return { status: 'loading' }
  if (available && providers.isError) return { status: 'error', error: providers.error }
  if (available && !providers.data) return { status: 'loading' }
  return {
    status: 'ready',
    prefs: prefs.data,
    brand: brand.data,
    items: checklistItems({
      prefs: prefs.data,
      brand: brand.data,
      accounts: accounts.data.total,
      providers: available ? (providers.data?.length ?? 0) : null,
    }),
  }
}
