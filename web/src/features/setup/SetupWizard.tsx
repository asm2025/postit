import { useEffect, useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { useLocation, useNavigate } from 'react-router'
import { ErrorText } from '@/components/kit/ErrorText'
import { FormField } from '@/components/kit/FormField'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { PageHeader } from '@/components/kit/PageHeader'
import { Button } from '@/components/ui/button'
import { Textarea } from '@/components/ui/textarea'
import type { JustAdded } from '@/features/ai/providerForm'
import { TestResultLine } from '@/features/ai/TestResultLine'
import { useSaveBrandProfile, type BrandProfile } from '@/features/brand/queries'
import { effectiveZone, zoneOptions } from '@/features/me/timeZones'
import { useUpdatePreferences, type Preferences } from '@/features/me/usePreferences'
import { LanguageSwitch } from '@/i18n/LanguageSwitch'
import { MULTILINGUAL } from '@/i18n/locales'
import type { ChecklistItem } from './checklist'
import { setReturnPath, takeReturnPath } from './returnPath'
import { useSetupData } from './useSetupData'

/** The wizard's page: waits for what decides its steps, then runs them. */
export function SetupWizard() {
  const { t } = useTranslation('setup')
  const data = useSetupData()
  return (
    <div className="flex max-w-2xl flex-col gap-6">
      <PageHeader eyebrow={t('eyebrow')} title={t('title')}>
        <p className="text-sm text-muted-foreground">{t('intro')}</p>
      </PageHeader>
      {data.status === 'ready' ? (
        <Steps prefs={data.prefs} brand={data.brand} items={data.items} />
      ) : data.status === 'error' ? (
        <ErrorText error={data.error} />
      ) : (
        <p className="text-muted-foreground">{t('loading')}</p>
      )}
    </div>
  )
}

function Steps({ prefs, brand, items }: { prefs: Preferences; brand: BrandProfile; items: ChecklistItem[] }) {
  const { t } = useTranslation('setup')
  const navigate = useNavigate()
  const update = useUpdatePreferences()
  const saveBrand = useSaveBrandProfile()
  // The provider just added from the AI step, when its connection test did not pass.
  const added = useLocation().state as JustAdded | null
  const broken = added && !added.test?.ok ? added : null
  // Resumes at the first step not done, or at the AI step to say what is wrong with the provider just added; mounted
  // once the data is in, so a save never moves it.
  const [index, setIndex] = useState(() => {
    const ai = broken ? items.findIndex((i) => i.id === 'ai') : -1
    const first = ai !== -1 ? ai : items.findIndex((i) => !i.done)
    return first === -1 ? items.length - 1 : first
  })
  useEffect(() => {
    // A return path left by an abandoned connect flow must not send a later connection back here.
    takeReturnPath()
  }, [])
  const [zone, setZone] = useState(() => effectiveZone(prefs.timezone ?? null))
  const [description, setDescription] = useState(brand.description)
  const [audience, setAudience] = useState(brand.audience)
  const [offerings, setOfferings] = useState(brand.offerings)
  const step = items[index]
  const last = index === items.length - 1
  // Back from connecting an account or adding a provider: says how to go on.
  const hint = t('continue', { action: last ? t('finish') : t('next') })
  const advance = () => {
    if (last) finish()
    else setIndex(index + 1)
  }
  const finish = () => {
    update.mutate(
      { setup_completed: true },
      {
        onSuccess: () => {
          void navigate('/')
        },
      },
    )
  }
  const options = useMemo(() => zoneOptions(...(prefs.timezone ? [prefs.timezone] : []), zone), [prefs.timezone, zone])
  const goTo = (to: string) => {
    // Comes back here once the account or provider exists.
    setReturnPath('/setup')
    void navigate(to)
  }
  const next = () => {
    if (step.id === 'language') {
      update.mutate({ timezone: zone }, { onSuccess: advance })
    } else if (step.id === 'brand' && [description, audience, offerings].some((v) => v.trim() !== '')) {
      // The other fields stay as they are; the profile is replaced whole.
      saveBrand.mutate(
        {
          description: description.trim(),
          audience: audience.trim(),
          offerings: offerings.trim(),
          avoid_words: brand.avoid_words,
          examples: brand.examples,
          default_language: brand.default_language,
        },
        { onSuccess: advance },
      )
    } else {
      advance()
    }
  }
  const busy = update.isPending || saveBrand.isPending

  return (
    <section aria-labelledby="setup-step" className="flex flex-col gap-4 rounded-xl border border-line bg-surface p-5">
      <p className="text-xs text-muted-foreground">{t('progress', { current: index + 1, total: items.length })}</p>
      <h2 id="setup-step" className="font-display text-xl font-semibold">
        {t(`${step.id}.title`)}
      </h2>
      <p className="text-sm text-muted-foreground">{t(`${step.id}.body`)}</p>
      {step.id === 'language' && (
        <div className="flex flex-col gap-3">
          {MULTILINGUAL && (
            <FormField label={t('language.languageLabel')}>
              <LanguageSwitch persist />
            </FormField>
          )}
          <FormField label={t('language.label')}>
            <OptionSelect aria-label={t('language.label')} value={zone} options={options} onChange={setZone} />
          </FormField>
        </div>
      )}
      {step.id === 'brand' && (
        <div className="flex flex-col gap-3">
          <FormField label={t('brand.description')}>
            <Textarea
              dir="auto"
              value={description}
              onChange={(e) => {
                setDescription(e.target.value)
              }}
            />
          </FormField>
          <FormField label={t('brand.audience')}>
            <Textarea
              dir="auto"
              value={audience}
              onChange={(e) => {
                setAudience(e.target.value)
              }}
            />
          </FormField>
          <FormField label={t('brand.offerings')}>
            <Textarea
              dir="auto"
              value={offerings}
              onChange={(e) => {
                setOfferings(e.target.value)
              }}
            />
          </FormField>
          <p className="text-xs text-muted-foreground">{t('brand.more')}</p>
        </div>
      )}
      {step.id === 'account' && (
        <StepAction
          done={step.done}
          doneText={t('account.done')}
          hint={hint}
          action={t('account.action')}
          onClick={() => {
            goTo(step.to)
          }}
        />
      )}
      {step.id === 'ai' && broken && (
        <div className="flex flex-col gap-2">
          {broken.test && <TestResultLine result={broken.test} />}
          <p className="text-sm">{t(broken.test ? 'ai.failed' : 'ai.untested')}</p>
          <p className="text-sm text-muted-foreground">{hint}</p>
        </div>
      )}
      {step.id === 'ai' && (
        <StepAction
          done={step.done && !broken}
          doneText={t('ai.done')}
          hint={hint}
          action={t('ai.action')}
          onClick={() => {
            goTo(step.to)
          }}
        />
      )}
      <ErrorText error={update.error ?? saveBrand.error} />
      <div className="flex flex-wrap items-center gap-2">
        <Button disabled={busy} onClick={next}>
          {last ? t('finish') : t('next')}
        </Button>
        {!last && (
          <Button variant="outline" disabled={busy} onClick={advance}>
            {t('skip')}
          </Button>
        )}
        <Button variant="ghost" className="ms-auto" disabled={busy} onClick={finish}>
          {t('skipSetup')}
        </Button>
      </div>
    </section>
  )
}

function StepAction({
  done,
  doneText,
  hint,
  action,
  onClick,
}: {
  done: boolean
  doneText: string
  /** How to go on once the step is done. */
  hint: string
  action: string
  onClick: () => void
}) {
  return (
    <div className="flex flex-col items-start gap-2">
      {done && (
        <>
          <p className="text-sm font-medium">{doneText}</p>
          <p className="text-sm text-muted-foreground">{hint}</p>
        </>
      )}
      <Button variant="outline" onClick={onClick}>
        {action}
      </Button>
    </div>
  )
}
