import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { Panel, PanelTitle } from '@/components/Panel'
import { ErrorText } from '@/components/kit/ErrorText'
import { Button } from '@/components/ui/button'
import { useUpdatePreferences } from '@/features/me/usePreferences'
import { useSetupData } from './useSetupData'

/** The first-run items still open, with a way to hide them. Hidden when all are done or dismissed. */
export function SetupChecklist() {
  const { t } = useTranslation('setup')
  const data = useSetupData()
  const update = useUpdatePreferences()
  if (data.status !== 'ready' || data.prefs.checklist_dismissed) return null
  const open = data.items.filter((i) => !i.done)
  if (open.length === 0) return null
  return (
    <Panel aria-labelledby="setup-checklist-h">
      <PanelTitle id="setup-checklist-h">{t('checklist.title')}</PanelTitle>
      <ul className="flex flex-col gap-2">
        {open.map((item) => (
          <li key={item.id}>
            <Link to={item.to}>{t(`checklist.${item.id}`)}</Link>
          </li>
        ))}
      </ul>
      <ErrorText error={update.error} />
      <Button
        variant="outline"
        size="sm"
        className="self-start"
        disabled={update.isPending}
        onClick={() => {
          update.mutate({ checklist_dismissed: true })
        }}
      >
        {t('checklist.dismiss')}
      </Button>
    </Panel>
  )
}
