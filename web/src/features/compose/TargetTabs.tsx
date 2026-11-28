import type { ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { Accordion, AccordionContent, AccordionItem, AccordionTrigger } from '@/components/ui/accordion'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import type { Account } from '@/features/accounts/queries'
import { useMediaQuery } from '@/lib/useMediaQuery'
import { TargetHeading, TargetTab } from './TargetTab'
import { useTargetInfo } from './useTargetInfo'

/**
 * One tab per target, an accordion on a narrow screen. The active target is the page's, so a fix can open
 * the account it is about.
 */
export function TargetTabs({
  active,
  onActive,
  readOnly,
  directContent,
}: {
  active: string | null
  onActive: (account: string) => void
  readOnly: boolean
  directContent?: (account: Account) => ReactNode
}) {
  const { t } = useTranslation('compose')
  const wide = useMediaQuery('(min-width: 768px)')
  const targets = useTargetInfo()
  if (targets.length === 0) return null
  const current = targets.some((x) => x.account.id === active) ? (active ?? '') : targets[0].account.id

  return (
    <section aria-labelledby="per-target-title" className="flex flex-col gap-3">
      <h2 id="per-target-title" className="font-display text-lg font-semibold">
        {t('target.title')}
      </h2>
      {wide ? (
        <Tabs value={current} onValueChange={onActive}>
          <TabsList className="flex-wrap">
            {targets.map((info) => (
              <TabsTrigger key={info.account.id} value={info.account.id}>
                <TargetHeading info={info} />
              </TabsTrigger>
            ))}
          </TabsList>
          {targets.map((info) => (
            <TabsContent key={info.account.id} value={info.account.id} className="pt-4">
              <TargetTab info={info} readOnly={readOnly} directContent={directContent} />
            </TabsContent>
          ))}
        </Tabs>
      ) : (
        <Accordion
          type="single"
          collapsible
          value={current}
          onValueChange={(v) => {
            if (v) onActive(v)
          }}
        >
          {targets.map((info) => (
            <AccordionItem key={info.account.id} value={info.account.id}>
              <AccordionTrigger>
                <TargetHeading info={info} />
              </AccordionTrigger>
              <AccordionContent>
                <TargetTab info={info} readOnly={readOnly} directContent={directContent} />
              </AccordionContent>
            </AccordionItem>
          ))}
        </Accordion>
      )}
    </section>
  )
}
