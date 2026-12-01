import { useTranslation } from 'react-i18next'
import { useMatches } from 'react-router'
import { Breadcrumbs, type Crumb } from '@/components/kit/Breadcrumbs'
import { CRUMB_NAMESPACES, trailOf, type CrumbT } from './crumbs'

/** `t` for crumb labels: the common namespace and the ones a trail names. */
export function useCrumbT(): CrumbT {
  return useTranslation([...CRUMB_NAMESPACES]).t
}

/** User text in a crumb: isolated, so a name in another script does not reorder the trail. */
export function nameCrumb(name: string): Crumb {
  return { label: <bdi dir="auto">{name}</bdi>, title: name }
}

/** The trail a data crumb component shows once it has its crumbs; it supplies the navigation's name. */
export function TrailView({ items }: { items: Crumb[] }) {
  const t = useCrumbT()
  return <Breadcrumbs label={t('shell.breadcrumbs')} items={items} />
}

/**
 * The trail of the page below, above its content: nothing on a top-level page. The one owner of the
 * trail; pages draw none of their own.
 */
export function TrailBar() {
  const t = useCrumbT()
  const trail = trailOf(useMatches())
  if (!trail) return null
  return (
    <div className="mb-5 min-w-0">
      {trail.kind === 'static' ? (
        <TrailView items={trail.items.map((item) => ({ label: t(item.label), to: item.to }))} />
      ) : (
        <trail.Trail params={trail.params} />
      )}
    </div>
  )
}
