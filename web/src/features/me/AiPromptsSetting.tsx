import { useId } from 'react'
import { useTranslation } from 'react-i18next'
import { ErrorText } from '@/components/kit/ErrorText'
import { Label } from '@/components/ui/label'
import { Switch } from '@/components/ui/switch'
import { useAiAvailable } from '@/features/ai/queries'
import { usePreferences, useUpdatePreferences } from './usePreferences'

/**
 * Whether generation prompts are kept in the owner's history. The server reads the owner's
 * choice for every generation in the owner's workspace, so this is about the user's own workspace
 * only. Absent on a server without AI.
 */
export function AiPromptsSetting() {
  const { t } = useTranslation('me')
  const id = useId()
  const available = useAiAvailable()
  const prefs = usePreferences()
  const update = useUpdatePreferences()
  if (available !== true || !prefs.data) return null
  return (
    <div className="flex flex-col gap-1">
      <div className="flex items-start justify-between gap-4">
        <div className="flex min-w-0 flex-col gap-1">
          <Label htmlFor={id}>{t('profile.aiPrompts.label')}</Label>
          <p id={`${id}-hint`} className="text-sm text-muted-foreground">
            {t('profile.aiPrompts.hint')}
          </p>
        </div>
        <Switch
          id={id}
          aria-describedby={`${id}-hint`}
          checked={prefs.data.store_ai_prompts}
          disabled={update.isPending}
          onCheckedChange={(on) => {
            update.mutate({ store_ai_prompts: on })
          }}
        />
      </div>
      {update.error != null && <ErrorText error={update.error} />}
    </div>
  )
}
