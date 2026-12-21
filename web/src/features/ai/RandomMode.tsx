import { useId, useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { ApiError } from '@/api/errors'
import { Button } from '@/components/ui/button'
import { Textarea } from '@/components/ui/textarea'
import { useAllAccounts } from '@/features/accounts/queries'
import { useComposer } from '@/features/compose/ComposerProvider'
import { TargetPicker } from '@/features/compose/TargetPicker'
import { MediaPicker } from '@/features/media/MediaPicker'
import { useMediaItems } from '@/features/media/queries'
import { useFormat } from '@/i18n/useFormat'
import { useAccess } from '@/workspace/useAccess'
import { generateInput, problemText } from './generateRequest'
import { ProviderRequired } from './ProviderRequired'
import { AiErrorText } from './ProviderSaid'
import { useAiProviders, type Generation } from './queries'
import { PROMPT_MAX, charCount, requestProblem, useAiGenerate } from './useAiGenerate'

/**
 * Random mode: describe the post, choose the accounts and the files, and let AI write everything. The
 * result lands in the same draft the editor works on, so the person edits it exactly as if they had
 * written it. It never asks before replacing: an empty draft has nothing to lose, and a draft with text
 * was confirmed once when the person switched here.
 */
export function RandomMode({
  onDone,
  onBack,
}: {
  onDone: (result: Generation, prompt: string) => void
  onBack: () => void
}) {
  const { t } = useTranslation(['ai', 'compose', 'common'])
  const { number } = useFormat()
  const composer = useComposer()
  const { state, dispatch } = composer
  const access = useAccess()
  const ai = useAiGenerate()
  const providers = useAiProviders()
  const accounts = useAllAccounts()
  const id = useId()
  const [prompt, setPrompt] = useState('')
  const [picking, setPicking] = useState(false)

  const list = providers.data ?? []
  const provider = list.find((p) => p.is_default) ?? list.at(0) ?? null
  const named = useMemo(
    () => (accounts.data ?? []).filter((a) => state.targets.includes(a.id)),
    [accounts.data, state.targets],
  )
  const sent = state.targets.filter((target) => named.some((a) => a.id === target))
  const mediaItems = useMediaItems(state.base.media.map((m) => m.media_id))
  const mediaIds = mediaItems.filter((m) => m.status === 'ready').map((m) => m.id)
  const problem = requestProblem({
    prompt,
    targets: sent,
    mediaIds,
    link: state.base.link,
    providerId: provider?.id ?? null,
    model: provider?.default_model ?? '',
  })
  const required =
    (providers.isSuccess && list.length === 0) ||
    (ai.error instanceof ApiError && ai.error.code === 'ai_provider_required')

  const run = async () => {
    if (!provider || problem !== null || ai.pending) return
    ai.reset()
    const result = await ai.generate(
      generateInput({
        prompt,
        targets: sent,
        language: '',
        mediaIds,
        link: state.base.link,
        providerId: provider.id,
        model: provider.default_model ?? '',
      }),
    )
    if (result === null) return
    // Targets taken off the post while the draft was written get nothing.
    const still = sent.filter((target) => composer.current().targets.includes(target))
    dispatch({ type: 'applyDraft', draft: result.draft, generationId: result.generation_id, sent: still })
    onDone(result, prompt)
  }

  return (
    <div className="flex flex-col gap-6">
      <p className="text-sm text-muted-foreground">{t('compose:mode.intro')}</p>
      <TargetPicker readOnly={false} />
      {required ? (
        <div className="flex flex-col items-start gap-3">
          <ProviderRequired own={access.own} />
          <Button variant="outline" onClick={onBack}>
            {t('compose:mode.backToEditor')}
          </Button>
        </div>
      ) : (
        <section className="flex flex-col gap-5">
          <div className="flex flex-col gap-1.5">
            <label htmlFor={`${id}-prompt`} className="text-sm font-medium">
              {t('ai:panel.prompt')}
            </label>
            <Textarea
              id={`${id}-prompt`}
              dir="auto"
              rows={6}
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

          <div className="flex flex-col gap-2">
            <span className="text-sm font-medium">{t('compose:mode.media')}</span>
            {state.base.media.length > 0 && (
              <ul className="flex flex-col gap-1.5">
                {state.base.media.map((m) => {
                  const name = mediaItems.find((x) => x.id === m.media_id)?.original_filename ?? '…'
                  return (
                    <li key={m.media_id} className="flex items-center gap-3 text-sm">
                      <bdi dir="auto">{name}</bdi>
                      <Button
                        size="sm"
                        variant="outline"
                        aria-label={t('compose:mode.removeMedia', { name })}
                        onClick={() => {
                          dispatch({
                            type: 'setBase',
                            patch: { media: state.base.media.filter((x) => x.media_id !== m.media_id) },
                          })
                        }}
                      >
                        {t('common:actions.delete')}
                      </Button>
                    </li>
                  )
                })}
              </ul>
            )}
            <Button
              variant="outline"
              className="w-fit"
              onClick={() => {
                setPicking(true)
              }}
            >
              {t('compose:mode.addMedia')}
            </Button>
            {picking && (
              <MediaPicker
                open
                onOpenChange={setPicking}
                selected={state.base.media.map((m) => m.media_id)}
                onConfirm={(ids) => {
                  const known = new Map(state.base.media.map((m) => [m.media_id, m.alt_text]))
                  dispatch({
                    type: 'setBase',
                    patch: {
                      media: ids.map((mediaId) => ({ media_id: mediaId, alt_text: known.get(mediaId) ?? null })),
                    },
                  })
                }}
              />
            )}
          </div>

          <div className="flex flex-col gap-2">
            <Button className="self-start" disabled={problem !== null || ai.pending} onClick={() => void run()}>
              {ai.pending ? t('ai:panel.generating') : t('ai:panel.generate')}
            </Button>
            {problem !== null && !ai.pending && (
              <p className="text-xs text-muted-foreground">
                {problem.kind === 'noModel' && provider
                  ? t('ai:panel.problem.noDefaultModel', { name: provider.name })
                  : problemText(problem, number)}
              </p>
            )}
          </div>
          <AiErrorText error={ai.error} />
          {providers.isError && <AiErrorText error={providers.error} />}
        </section>
      )}
    </div>
  )
}
