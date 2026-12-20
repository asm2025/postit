import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { OptionSelect, type Option } from '@/components/kit/OptionSelect'
import { useWorkspace, type WorkspaceDto } from './context'
import { hasUnsavedWork, setUnsavedWork } from './dirtyGuard'
import { ownerLabel, ownerTitle } from './ownerLabel'

const OWN = 'own'

/** The workspace the tab can act in: the user's own first, then each one a live grant opens. */
export function WorkspaceSwitcher() {
  const { t } = useTranslation()
  const { workspaces, actAs, switchTo } = useWorkspace()
  // The workspace the user picked while they had unsaved work: asked about before anything is thrown away.
  const [asking, setAsking] = useState<string | null | undefined>(undefined)
  // Nothing to choose between.
  if (workspaces.length < 2) return null

  // Two owners with one name are told apart by their emails.
  const owners = workspaces.filter((w) => !w.own).map((w) => w.owner)
  const name = (w: WorkspaceDto) => ownerLabel(w.owner, owners)
  const label = (w: WorkspaceDto): string => {
    if (w.own) return t('workspace.own')
    const parts = [t('workspace.of', { name: name(w) })]
    if (w.level) parts.push(t(`workspace.level.${w.level}`))
    if (w.all_accounts === false) parts.push(t('workspace.accounts', { count: w.account_ids?.length ?? 0 }))
    return parts.join(' · ')
  }
  // The narrow sidebar shows only whose workspace it is; the full label is the tooltip and fills the open list.
  const options: Option[] = workspaces.map((w) => ({
    value: w.own ? OWN : w.owner.id,
    label: label(w),
    short: w.own ? undefined : t('workspace.of', { name: name(w) }),
    title: w.own ? undefined : ownerTitle(w.owner),
  }))
  const change = (owner: string | null) => {
    if (hasUnsavedWork()) setAsking(owner)
    else switchTo(owner)
  }
  return (
    <div className="min-w-0 px-1">
      <OptionSelect
        aria-label={t('workspace.switcher')}
        fill
        value={actAs ?? OWN}
        options={options}
        onChange={(value) => {
          change(value === OWN || value === '' ? null : value)
        }}
      />
      <ConfirmDialog
        open={asking !== undefined}
        title={t('workspace.unsaved.title')}
        description={t('workspace.unsaved.body')}
        confirmLabel={t('workspace.unsaved.confirm')}
        destructive
        onCancel={() => {
          setAsking(undefined)
        }}
        onConfirm={() => {
          const owner = asking ?? null
          setAsking(undefined)
          // The user chose to throw the work away: the composer must not keep it for the next visit.
          setUnsavedWork(false)
          switchTo(owner)
        }}
      />
    </div>
  )
}
