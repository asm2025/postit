import { Trans, useTranslation } from 'react-i18next'
import { Button } from '@/components/ui/button'
import { useAllContactLists } from './queries'

/**
 * The heading of the contacts page when it shows one list's members: the list's name and size, and a way back to
 * every contact. The contacts below it are the page's own table, filtered by `list`.
 */
export function ListMembers({ listId, onClear }: { listId: string; onClear: () => void }) {
  const { t } = useTranslation('contacts')
  const lists = useAllContactLists()
  const list = lists.data?.find((l) => l.id === listId)
  if (!list) return null
  return (
    <section className="flex flex-wrap items-center gap-3">
      <h2 className="text-lg font-semibold">
        {/* The name is a component, not an interpolated value, so nothing in it is read as markup. */}
        <Trans t={t} i18nKey="membersOf" components={{ name: <bdi dir="auto">{list.name}</bdi> }} />
      </h2>
      <span className="text-sm text-muted-foreground">{t('membersCount', { count: list.members })}</span>
      <Button variant="outline" size="sm" onClick={onClear}>
        {t('clearList')}
      </Button>
    </section>
  )
}
