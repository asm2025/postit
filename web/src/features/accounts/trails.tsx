import type { Params } from 'react-router'
import { sectionCrumb } from '@/components/shell/crumbs'
import { nameCrumb, TrailView, useCrumbT } from '@/components/shell/TrailBar'
import { usePlatformsCached } from '@/features/platforms/queries'
import { useAccountCached } from './queries'

/** Accounts > the account's name. While the account loads the item reads "Account"; when it is gone, only Accounts shows. */
export function AccountTrail({ params }: { params: Params }) {
  const t = useCrumbT()
  const account = useAccountCached(params.id ?? '')
  const accounts = sectionCrumb(t, 'accounts')
  if (account.isError) return <TrailView items={[accounts]} />
  return (
    <TrailView
      items={[accounts, account.data ? nameCrumb(account.data.display_name) : { label: t('accounts:crumb.account') }]}
    />
  )
}

/** Accounts > Connect an account > the platform's name, from the platform catalog the page loads. */
export function ConnectPlatformTrail({ params }: { params: Params }) {
  const t = useCrumbT()
  const platforms = usePlatformsCached()
  const accounts = sectionCrumb(t, 'accounts')
  const connect = { label: t('accounts:crumb.connect'), to: '/accounts/connect' }
  if (platforms.isError) return <TrailView items={[accounts, connect]} />
  const found = platforms.data?.find((p) => p.platform === params.platform)
  // A catalog that loaded without this platform is an unknown one: the page says so, the trail stops at its parent.
  if (platforms.data && !found) return <TrailView items={[accounts, connect]} />
  return (
    <TrailView
      items={[accounts, connect, found ? nameCrumb(found.display_name) : { label: t('accounts:crumb.platform') }]}
    />
  )
}
