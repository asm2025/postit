import i18next from 'i18next'
import type { ComposerState, TargetOverride } from '@/features/compose/state'
import type { GenerateInput } from './queries'
import { MEDIA_MAX, PROMPT_MAX, TARGETS_MAX, type RequestProblem } from './useAiGenerate'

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

export function problemText(problem: RequestProblem, number: (n: number) => string): string {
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
