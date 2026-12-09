import type { Params } from 'react-router'
import { sectionCrumb } from '@/components/shell/crumbs'
import { nameCrumb, TrailView, useCrumbT } from '@/components/shell/TrailBar'
import { useContactCached } from './queries'

/** Contacts > the contact's address. While it loads the item reads "Contact"; when it is gone, only Contacts shows. */
export function ContactTrail({ params }: { params: Params }) {
  const t = useCrumbT()
  const contact = useContactCached(params.id ?? '')
  const section = sectionCrumb(t, 'contacts')
  if (contact.isError) return <TrailView items={[section]} />
  return (
    <TrailView
      items={[section, contact.data ? nameCrumb(contact.data.email) : { label: t('contacts:crumb.contact') }]}
    />
  )
}
