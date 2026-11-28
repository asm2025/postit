import i18next from 'i18next'
import type { Option } from '@/components/kit/OptionSelect'
import type { AiModel } from './queries'

/**
 * Splits models into the ones that look like text models and the rest. `kind` is a guess from
 * the ID, so the second list is never hidden or refused: it is listed after the first, with a
 * warning, and can still be chosen.
 */
export function splitModels(models: readonly AiModel[]): { text: AiModel[]; other: AiModel[] } {
  return { text: models.filter((m) => m.kind === 'text'), other: models.filter((m) => m.kind !== 'text') }
}

/** Options for a model picker: text models first, then the others marked as probably not for writing. */
export function modelOptions(models: readonly AiModel[]): Option[] {
  const { text, other } = splitModels(models)
  const note = i18next.t('models.other', { ns: 'ai' })
  return [
    ...text.map((m) => ({ value: m.id, label: m.id, dir: 'ltr' as const })),
    ...other.map((m) => ({ value: m.id, label: `${m.id} (${note})`, dir: 'ltr' as const })),
  ]
}

/** Whether the chosen model looks like one that does not write text, so the warning shows. */
export function isOtherModel(models: readonly AiModel[], id: string): boolean {
  return models.find((m) => m.id === id)?.kind === 'other'
}
