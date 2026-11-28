import i18next from 'i18next'
import { useId, useMemo, useState, type ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { ApiError } from '@/api/errors'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { AccountPicker } from '@/components/kit/AccountPicker'
import { ErrorText } from '@/components/kit/ErrorText'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { ViolationList, type Violation } from '@/components/kit/ViolationList'
import { Button } from '@/components/ui/button'
import { Checkbox } from '@/components/ui/checkbox'
import { Sheet, SheetContent, SheetDescription, SheetTitle } from '@/components/ui/sheet'
import { Textarea } from '@/components/ui/textarea'
import { useAllAccounts } from '@/features/accounts/queries'
import { useComposer } from '@/features/compose/ComposerProvider'
import type { ComposerState, TargetOverride } from '@/features/compose/state'
import { useMediaItems } from '@/features/media/queries'
import { agentText } from '@/i18n/agentText'
import { useFormat } from '@/i18n/useFormat'
import { useMediaQuery } from '@/lib/useMediaQuery'
import { useAccess } from '@/workspace/useAccess'
import { aiErrorText } from './failures'
import { GENERATION_LANGUAGES, languageName } from './languages'
import { isOtherModel, modelOptions } from './models'
import {
  useAiModels,
  useAiProviders,
  type AiModel,
  type AiProvider,
  type GenerateInput,
  type Generation,
} from './queries'
import {
  MEDIA_MAX,
  PROMPT_MAX,
  charCount,
  TARGETS_MAX,
  requestProblem,
  useAiGenerate,
  type RequestProblem,
} from './useAiGenerate'

/**
 * Whether applying a draft for `sent` would write over something: a target that has text of its own, or
 * the shared text it falls back to, or an override the user made. Targets that are not sent never count;
 * they keep what they have.
 */
export function wouldReplace(state: ComposerState, sent: readonly string[]): boolean {
  return sent.some((account) => {
    const override = state.overrides[account] as TargetOverride | undefined
    const text = override?.patch.text ?? state.base.text
    return text.trim() !== '' || Object.keys(override?.patch ?? {}).length > 0
  })
}

/** The panel's request for `generate`: language and link are left out when there is none. */
export function generateInput(form: {
  prompt: string
  targets: string[]
  language: string
  mediaIds: string[]
  link: string | null
  providerId: string
  model: string
}): GenerateInput {
  return {
    mode: 'post',
    prompt: form.prompt,
    targets: form.targets,
    ...(form.language !== '' ? { language: form.language } : {}),
    media_ids: form.mediaIds,
    ...(form.link !== null && form.link.trim() !== '' ? { link: form.link } : {}),
    provider_id: form.providerId,
    ...(form.model !== '' ? { model: form.model } : {}),
  }
}

const translate = i18next.t.bind(i18next) as (key: string, options?: object) => string

function problemText(problem: RequestProblem, number: (n: number) => string): string {
  switch (problem.kind) {
    case 'promptTooLong':
      return translate('ai:panel.problem.promptTooLong', { over: number(problem.over), max: number(PROMPT_MAX) })
    case 'tooManyTargets':
      return translate('ai:panel.problem.tooManyTargets', { max: TARGETS_MAX })
    case 'tooManyMedia':
      return translate('ai:panel.problem.tooManyMedia', { max: MEDIA_MAX })
    default:
      return translate(`ai:panel.problem.${problem.kind}`)
  }
}

/** What to tell someone who cannot write because no provider is set up: the owner can fix it, a delegate cannot. */
function ProviderRequired({ own }: { own: boolean }) {
  const { t } = useTranslation('ai')
  return own ? (
    <p role="alert" className="flex flex-wrap items-center gap-2 text-sm">
      {t('panel.required.ownerHelp')}
      <Button asChild size="sm">
        <Link to="/ai/new">{t('panel.required.owner')}</Link>
      </Button>
    </p>
  ) : (
    <p role="alert" className="text-sm">
      {t('panel.required.delegate')}
    </p>
  )
}

/**
 * Drafts variants for several targets from one prompt and fills the composer. The draft is the user's to
 * read and change; a failed request leaves the composer exactly as it was.
 */
export function AiPanel({ onFix }: { onFix: (target: string | null, violation: Violation) => void }) {
  const { t } = useTranslation(['ai', 'common'])
  const { number } = useFormat()
  const composer = useComposer()
  const { state, dispatch } = composer
  const access = useAccess()
  const ai = useAiGenerate()
  const providers = useAiProviders()
  const accounts = useAllAccounts()
  const desktop = useMediaQuery('(min-width: 1024px)')
  const ids = useId()

  const [open, setOpen] = useState(false)
  const [prompt, setPrompt] = useState('')
  const [excluded, setExcluded] = useState<string[]>([])
  const [language, setLanguage] = useState('')
  const [mediaOff, setMediaOff] = useState<string[]>([])
  const [providerChoice, setProviderChoice] = useState<string | null>(null)
  const [modelChoice, setModelChoice] = useState<Partial<Record<string, string>>>({})
  const [showAll, setShowAll] = useState<string | null>(null)
  const [shown, setShown] = useState<Generation | null>(null)
  const [asking, setAsking] = useState<{ result: Generation; sent: string[] } | null>(null)

  const list: AiProvider[] = providers.data ?? []
  const provider = list.find((p) => p.id === providerChoice) ?? list.find((p) => p.is_default) ?? list.at(0) ?? null
  const live = useAiModels(provider?.id, { enabled: showAll !== null && showAll === provider?.id })
  const models: AiModel[] = live.data?.models ?? provider?.models ?? []
  const model = provider ? (modelChoice[provider.id] ?? provider.default_model ?? '') : ''

  const named = useMemo(
    () => (accounts.data ?? []).filter((a) => state.targets.includes(a.id)),
    [accounts.data, state.targets],
  )
  const sent = state.targets.filter((id) => !excluded.includes(id) && named.some((a) => a.id === id))
  const mediaItems = useMediaItems(state.base.media.map((m) => m.media_id))
  const readyIds = mediaItems.filter((m) => m.status === 'ready').map((m) => m.id)
  const mediaIds = state.base.media
    .map((m) => m.media_id)
    .filter((id) => readyIds.includes(id) && !mediaOff.includes(id))

  const problem = requestProblem({
    prompt,
    targets: sent,
    mediaIds,
    link: state.base.link,
    providerId: provider?.id ?? null,
  })
  const required =
    (providers.isSuccess && list.length === 0) ||
    (ai.error instanceof ApiError && ai.error.code === 'ai_provider_required')

  const refused =
    ai.error instanceof ApiError && ai.error.code === 'validation_failed' && ai.error.violations.length > 0
      ? ai.error.violations
      : null

  const apply = (result: Generation, targets: string[]) => {
    dispatch({ type: 'applyDraft', draft: result.draft, generationId: result.generation_id, sent: targets })
    setShown(result)
  }

  const run = async () => {
    if (!provider || problem !== null || ai.pending) return
    setShown(null)
    ai.reset()
    const targets = sent
    const result = await ai.generate(
      generateInput({
        prompt,
        targets,
        language,
        mediaIds,
        link: state.base.link,
        providerId: provider.id,
        model,
      }),
    )
    if (result === null) return
    if (wouldReplace(composer.current(), targets)) setAsking({ result, sent: targets })
    else apply(result, targets)
  }

  const kept = asking ? state.targets.filter((id) => !asking.sent.includes(id)) : []
  const nameOf = (id: string) => accounts.data?.find((a) => a.id === id)?.display_name ?? id
  const selectedModel = models.find((m) => m.id === model)
  const reports = shown
    ? Object.entries(shown.violations)
        .filter(([, violations]) => violations.length > 0)
        .map(([account_id, violations]) => ({ account_id, violations }))
    : []

  const body: ReactNode = (
    <div className="flex flex-col gap-4">
      <p className="text-sm text-muted-foreground">{t('ai:panel.intro')}</p>
      {required ? (
        <ProviderRequired own={access.own} />
      ) : (
        <>
          <div className="flex flex-col gap-1.5">
            <label htmlFor={`${ids}-prompt`} className="text-sm font-medium">
              {t('ai:panel.prompt')}
            </label>
            <Textarea
              id={`${ids}-prompt`}
              dir="auto"
              rows={5}
              value={prompt}
              onChange={(e) => {
                setPrompt(e.target.value)
              }}
            />
            <div className="flex justify-between gap-3 text-xs text-muted-foreground">
              <span>{t('ai:panel.promptHelp')}</span>
              <span className={charCount(prompt) > PROMPT_MAX ? 'text-destructive' : undefined}>
                {t('ai:panel.counter', { used: number(charCount(prompt)), max: number(PROMPT_MAX) })}
              </span>
            </div>
          </div>

          <div className="flex flex-col gap-1.5">
            <span className="text-sm font-medium">{t('ai:panel.targets')}</span>
            {named.length === 0 ? (
              <p className="text-sm text-muted-foreground">{t('ai:panel.noTargets')}</p>
            ) : (
              <AccountPicker
                value={sent}
                accounts={named}
                onChange={(next) => {
                  setExcluded(named.map((a) => a.id).filter((id) => !next.includes(id)))
                }}
              />
            )}
          </div>

          <div className="flex flex-col gap-1.5">
            <span className="text-sm font-medium">{t('ai:panel.language')}</span>
            <OptionSelect
              aria-label={t('ai:panel.language')}
              value={language}
              anyLabel={t('ai:panel.auto')}
              options={GENERATION_LANGUAGES.map((tag) => ({ value: tag, label: languageName(tag) }))}
              onChange={setLanguage}
            />
            {language === '' && <p className="text-xs text-muted-foreground">{t('ai:panel.autoHelp')}</p>}
          </div>

          {state.base.media.length > 0 && (
            <div className="flex flex-col gap-1.5" role="group" aria-label={t('ai:panel.media')}>
              <span className="text-sm font-medium">{t('ai:panel.media')}</span>
              {state.base.media.map((m, i) => {
                const item = mediaItems.find((x) => x.id === m.media_id)
                const ready = readyIds.includes(m.media_id)
                const id = `${ids}-media-${String(i)}`
                return (
                  <div key={m.media_id} className="flex items-center gap-2.5 ps-1">
                    <Checkbox
                      id={id}
                      checked={ready && !mediaOff.includes(m.media_id)}
                      disabled={!ready}
                      onCheckedChange={(on) => {
                        setMediaOff(on === true ? mediaOff.filter((x) => x !== m.media_id) : [...mediaOff, m.media_id])
                      }}
                    />
                    <label htmlFor={id} dir="auto" className="text-sm">
                      {item?.original_filename ?? '…'}
                    </label>
                    {!ready && item && (
                      <span className="text-xs text-muted-foreground">{t('ai:panel.mediaNotReady')}</span>
                    )}
                  </div>
                )
              })}
            </div>
          )}

          {provider && (
            <div className="flex flex-col gap-3">
              <div className="flex flex-col gap-1.5">
                <span className="text-sm font-medium">{t('ai:panel.provider')}</span>
                <OptionSelect
                  aria-label={t('ai:panel.provider')}
                  value={provider.id}
                  options={list.map((p) => ({ value: p.id, label: p.name }))}
                  onChange={(id) => {
                    setProviderChoice(id)
                  }}
                />
              </div>
              <div className="flex flex-col gap-1.5">
                <span className="text-sm font-medium">{t('ai:panel.model')}</span>
                <OptionSelect
                  aria-label={t('ai:panel.model')}
                  value={model}
                  anyLabel={t('ai:panel.modelDefault')}
                  options={modelOptions(models)}
                  onChange={(id) => {
                    setModelChoice({ ...modelChoice, [provider.id]: id })
                  }}
                />
                {showAll !== provider.id && (
                  <Button
                    variant="ghost"
                    size="sm"
                    className="self-start"
                    onClick={() => {
                      setShowAll(provider.id)
                    }}
                  >
                    {t('ai:panel.showAllModels')}
                  </Button>
                )}
                {live.isFetching && <p className="text-xs text-muted-foreground">{t('ai:panel.loadingModels')}</p>}
                {live.error ? <ErrorText error={aiErrorText(live.error)} /> : null}
                {model !== '' && isOtherModel(models, model) && (
                  <p role="status" className="text-xs text-muted-foreground">
                    {t('ai:models.otherWarning')}
                  </p>
                )}
                {mediaIds.length > 0 && selectedModel?.images === false && (
                  <p role="status" className="text-xs text-muted-foreground">
                    {t('ai:panel.ignoresImages')}
                  </p>
                )}
              </div>
            </div>
          )}

          <div className="flex flex-col gap-2">
            <Button className="self-start" disabled={problem !== null || ai.pending} onClick={() => void run()}>
              {ai.pending ? t('ai:panel.generating') : t('ai:panel.generate')}
            </Button>
            {problem !== null && !ai.pending && prompt !== '' && (
              <p className="text-xs text-muted-foreground">{problemText(problem, number)}</p>
            )}
            {problem?.kind === 'promptRequired' && prompt === '' && (
              <p className="text-xs text-muted-foreground">{problemText(problem, number)}</p>
            )}
          </div>
          {ai.error != null &&
            (refused ? <ViolationText violations={refused} /> : <ErrorText error={aiErrorText(ai.error)} />)}
        </>
      )}

      {shown && (
        <div className="flex flex-col gap-3 border-t pt-3" aria-live="polite">
          <p role="status" className="text-sm">
            {t('ai:panel.done')}
          </p>
          {reports.length > 0 && (
            <div className="flex flex-col gap-1.5">
              <p className="text-sm font-medium">{t('ai:panel.problems')}</p>
              <ViolationList violations={[]} targets={reports} accounts={accounts.data ?? []} onFix={onFix} />
            </div>
          )}
          {shown.notes.length > 0 && (
            <div className="flex flex-col gap-1">
              <p className="text-sm font-medium">{t('ai:panel.notes')}</p>
              <ul className="flex flex-col gap-1 ps-4 text-sm">
                {shown.notes.map((note, i) => (
                  <li key={i} className="list-disc">
                    {agentText(note)}
                  </li>
                ))}
              </ul>
            </div>
          )}
          {shown.usage && (
            <p className="text-xs text-muted-foreground">
              {t('ai:panel.usage', {
                input: number(shown.usage.input_tokens),
                output: number(shown.usage.output_tokens),
              })}
            </p>
          )}
        </div>
      )}
      {state.beforeDraft !== null && (
        <Button
          variant="outline"
          className="self-start"
          onClick={() => {
            dispatch({ type: 'undoDraft' })
            setShown(null)
          }}
        >
          {t('ai:panel.undo')}
        </Button>
      )}
    </div>
  )

  return (
    <section aria-labelledby={`${ids}-title`} className="flex flex-col gap-3">
      <div className="flex flex-wrap items-center gap-3">
        <h2 id={`${ids}-title`} className="font-display text-lg font-semibold">
          {t('ai:panel.title')}
        </h2>
        <Button
          variant="outline"
          aria-expanded={open}
          onClick={() => {
            setOpen((o) => !o)
          }}
        >
          {open ? t('ai:panel.close') : t('ai:panel.open')}
        </Button>
      </div>
      {open &&
        (desktop ? (
          <div className="rounded-xl border p-4">{body}</div>
        ) : (
          <Sheet open onOpenChange={setOpen}>
            <SheetContent side="inline-end" className="w-full overflow-y-auto p-4 sm:max-w-md">
              <SheetTitle>{t('ai:panel.title')}</SheetTitle>
              <SheetDescription className="sr-only">{t('ai:panel.intro')}</SheetDescription>
              {body}
            </SheetContent>
          </Sheet>
        ))}
      <ConfirmDialog
        open={asking !== null}
        title={t('ai:panel.replace.title', { count: asking?.sent.length ?? 0 })}
        description={
          <>
            {t('ai:panel.replace.body')}
            {kept.length > 0 && <> {t('ai:panel.replace.kept', { names: kept.map(nameOf).join(', ') })}</>}
          </>
        }
        confirmLabel={t('ai:panel.replace.confirm')}
        onCancel={() => {
          setAsking(null)
        }}
        onConfirm={() => {
          if (asking) apply(asking.result, asking.sent)
          setAsking(null)
        }}
      />
    </section>
  )
}

/** A refused request's violations, in the server's words. */
function ViolationText({ violations }: { violations: { code: string; params?: Record<string, unknown> }[] }) {
  const translate = useTranslation().t as unknown as (key: string, options?: object) => string
  return (
    <ul role="alert" className="flex flex-col gap-1 text-sm text-destructive">
      {violations.map((v, i) => {
        const message = v.params?.message
        return (
          <li key={i}>
            {v.code === 'agent_rule' && message
              ? agentText(message as { key: string; en: string })
              : translate(`violations:${v.code}`, v.params ?? {})}
          </li>
        )
      })}
    </ul>
  )
}
