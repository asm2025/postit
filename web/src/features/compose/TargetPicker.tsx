import { useTranslation } from 'react-i18next'
import { AccountPicker } from '@/components/kit/AccountPicker'
import { EmptyState } from '@/components/kit/EmptyState'
import { Button } from '@/components/ui/button'
import { useAllAccounts, useTargetGroups } from '@/features/accounts/queries'
import { useAccess } from '@/workspace/useAccess'
import { useComposer } from './ComposerProvider'

/**
 * Where the post goes: the accounts the caller reaches (one that needs reconnecting is shown, not pickable) and
 * the target groups, which are expanded here to the accounts of theirs the caller sees.
 */
export function TargetPicker({ readOnly }: { readOnly: boolean }) {
  const { t } = useTranslation(['compose', 'accounts'])
  const { state, dispatch } = useComposer()
  const accounts = useAllAccounts()
  const groups = useTargetGroups(1, 100)
  const visible = accounts.data ?? []
  const own = useAccess().own
  // Targets whose account is gone (disconnected since) are still on the post; the owner can take them off.
  const gone = own && accounts.data ? state.targets.filter((id) => !visible.some((a) => a.id === id)) : []

  const addGroup = (ids: string[]) => {
    const pickable = ids.filter((id) => visible.some((a) => a.id === id && a.status === 'active'))
    dispatch({ type: 'setTargets', targets: [...new Set([...state.targets, ...pickable])] })
  }

  return (
    <section aria-labelledby="targets-title" className="flex flex-col gap-3">
      <h2 id="targets-title" className="font-display text-lg font-semibold">
        {t('compose:targets.title')}
      </h2>
      {accounts.data && visible.length === 0 && <EmptyState>{t('compose:targets.noAccounts')}</EmptyState>}
      {!readOnly && groups.data && groups.data.data.length > 0 && (
        <div className="flex flex-wrap items-center gap-2" role="group" aria-label={t('compose:targets.groups')}>
          {groups.data.data.map((g) => (
            <Button
              key={g.id}
              type="button"
              size="sm"
              variant="outline"
              onClick={() => {
                addGroup(g.account_ids)
              }}
            >
              {t('compose:targets.addGroup', { name: g.name })}
            </Button>
          ))}
        </div>
      )}
      {visible.length > 0 && (
        <AccountPicker
          value={state.targets}
          accounts={visible}
          disabled={(a) =>
            readOnly
              ? t('compose:targets.readOnly')
              : a.status === 'active' || state.targets.includes(a.id)
                ? null
                : t(`accounts:status.${a.status}`)
          }
          onChange={(targets) => {
            dispatch({ type: 'setTargets', targets })
          }}
        />
      )}
      {gone.length > 0 && (
        <ul className="flex flex-col gap-1.5">
          {gone.map((id) => (
            <li key={id} className="flex items-center gap-3 text-sm text-muted-foreground">
              {t('compose:targets.unavailable')}
              {!readOnly && (
                <Button
                  type="button"
                  size="sm"
                  variant="outline"
                  onClick={() => {
                    dispatch({ type: 'setTargets', targets: state.targets.filter((x) => x !== id) })
                  }}
                >
                  {t('compose:targets.removeUnavailable')}
                </Button>
              )}
            </li>
          ))}
        </ul>
      )}
      {state.targets.length === 0 && visible.length > 0 && (
        <p className="text-sm text-muted-foreground">{t('compose:targets.pickOne')}</p>
      )}
    </section>
  )
}
