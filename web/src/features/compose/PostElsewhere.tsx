import { useTranslation } from 'react-i18next'
import { EmptyState } from '@/components/kit/EmptyState'
import { Button } from '@/components/ui/button'
import { useWorkspace, type WorkspaceDto } from '@/workspace/context'

/**
 * A post's link was opened in a workspace that does not hold it, and another workspace of the user's does: say
 * which, and offer the switch, as the links inside the app do. The switch keeps this address (a detail page
 * otherwise leaves for the home page), and the page remounts in the workspace that holds the post.
 */
export function PostElsewhere({ workspace }: { workspace: WorkspaceDto }) {
  const { t } = useTranslation('compose')
  const { switchTo } = useWorkspace()
  const name = workspace.owner.display_name
  return (
    <div className="flex flex-col items-start gap-3">
      <EmptyState>{workspace.own ? t('page.elsewhereOwn') : t('page.elsewhere', { name })}</EmptyState>
      <Button
        onClick={() => {
          switchTo(workspace.own ? null : workspace.owner.id, { stay: true })
        }}
      >
        {workspace.own ? t('page.switchOwn') : t('page.switchTo', { name })}
      </Button>
    </div>
  )
}
