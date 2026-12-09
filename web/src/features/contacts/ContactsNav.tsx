import { useTranslation } from 'react-i18next'
import { NavLink } from 'react-router'
import { pillClass } from '@/components/kit/pill'
import { useAccess } from '@/workspace/useAccess'

const LINKS = [
  { to: '/contacts', label: 'contacts', end: true },
  { to: '/contacts/lists', label: 'lists', end: false },
  { to: '/contacts/suppressions', label: 'suppressions', end: false },
] as const

/** Where contact import starts: the owner's page for mapping and uploading a CSV file. */
export const IMPORT_PATH = '/contacts/import'

/** Sub-navigation shared by the contacts, lists, and suppressions pages. Importing is the owner's. */
export function ContactsNav() {
  const { t } = useTranslation('contacts')
  const owner = useAccess().own
  return (
    <nav aria-label={t('nav.label')} className="flex flex-wrap gap-1.5">
      {LINKS.map((l) => (
        <NavLink key={l.to} to={l.to} end={l.end} className={({ isActive }) => pillClass(isActive)}>
          {t(`nav.${l.label}`)}
        </NavLink>
      ))}
      {owner && (
        <NavLink to={IMPORT_PATH} className={({ isActive }) => pillClass(isActive)}>
          {t('nav.import')}
        </NavLink>
      )}
    </nav>
  )
}
