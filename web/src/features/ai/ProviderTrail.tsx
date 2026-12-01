import type { Params } from 'react-router'
import { sectionCrumb } from '@/components/shell/crumbs'
import { nameCrumb, TrailView, useCrumbT } from '@/components/shell/TrailBar'
import { useAiProviderCached } from './queries'

/** AI providers > the provider's name. While it loads the item reads "Provider"; when it is gone, only AI providers shows. */
export function ProviderTrail({ params }: { params: Params }) {
  const t = useCrumbT()
  const provider = useAiProviderCached(params.id ?? '')
  const section = sectionCrumb(t, 'ai')
  if (provider.isError) return <TrailView items={[section]} />
  return (
    <TrailView items={[section, provider.data ? nameCrumb(provider.data.name) : { label: t('ai:crumb.provider') }]} />
  )
}
