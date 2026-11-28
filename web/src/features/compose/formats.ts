import type { components } from '@/api/schema'

export type Descriptor = components['schemas']['AgentDescriptor']
export type FormatSpec = components['schemas']['FormatSpec']

/**
 * The format a post would go out in for one account, as far as the screen needs to know: the format an option
 * selects, else the one the validation engine infers (no media is `text`; otherwise the first format whose media
 * rules take these files). Used for the counter and for hints; the server decides what is valid.
 */
export function selectedFormat(
  descriptor: Descriptor,
  options: Record<string, unknown>,
  media: readonly { kind: components['schemas']['MediaKind'] }[],
): FormatSpec | null {
  const chosen = descriptor.formats.find((f) => f.selected_by && options[f.selected_by.option] === f.selected_by.value)
  if (chosen) return chosen
  const inferable = descriptor.formats.filter((f) => !f.selected_by)
  if (media.length === 0) {
    return inferable.find((f) => f.id === 'text') ?? inferable.find((f) => f.media.min_count === 0) ?? null
  }
  return (
    inferable.find(
      (f) =>
        media.length >= f.media.min_count &&
        media.length <= f.media.max_count &&
        media.every((m) => f.media.kinds.includes(m.kind)),
    ) ?? null
  )
}
