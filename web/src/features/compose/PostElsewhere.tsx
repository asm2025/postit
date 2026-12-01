import { useTranslation } from 'react-i18next'
import { useLocation, useNavigate } from 'react-router'
import { EmptyState } from '@/components/kit/EmptyState'
import { Button } from '@/components/ui/button'
import { useWorkspace, type WorkspaceDto } from '@/workspace/context'

/**
 * A post's link was opened in a workspace that does not hold it, and another workspace of the user's does: say
 * which, and offer the switch, as the links inside the app do. The switch leaves the composer for the home page
 * (a detail page never loads as "not found" in the next workspace), so it goes back to this address.
 */
export function PostElsewhere({ workspace }: { workspace: WorkspaceDto }) {
  const { t } = useTranslation('compose')
  const { switchTo } = useWorkspace()
  const navigate = useNavigate()
  const { pathname, search } = useLocation()
  const name = workspace.owner.display_name
  return (
    <div className="flex flex-col items-start gap-3">
      <EmptyState>{workspace.own ? t('page.elsewhereOwn') : t('page.elsewhere', { name })}</EmptyState>
      <Button
        onClick={() => {
          switchTo(workspace.own ? null : workspace.owner.id)
          void navigate(`${pathname}${search}`)
        }}
      >
        {workspace.own ? t('page.switchOwn') : t('page.switchTo', { name })}
      </Button>
    </div>
  )
}
