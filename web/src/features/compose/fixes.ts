import type { Violation } from '@/components/kit/ViolationList'
import type { ComposerAction, ComposerState, TargetOverride } from './state'

/** Where a "shorten the text" fix leaves the user: in that text, with the limit in view. */
export interface FocusText {
  focus: 'text'
  /** The account whose own text it is, or null for the shared post. */
  account: string | null
  max: number
  /** Done first: giving the account its own text to shorten. */
  open?: ComposerAction
}

const ownOf = (state: ComposerState, account: string): TargetOverride | undefined =>
  account in state.overrides ? state.overrides[account] : undefined

/**
 * What a fix the user can apply does: an action on the draft, a place to put the cursor, or nothing (`fit` and
 * `trim` stay hints until the media tools arrive). `target` is the account, or null for the shared post.
 */
export function applyFix(
  state: ComposerState,
  target: string | null,
  violation: Violation,
): ComposerAction | FocusText | null {
  const fix = violation.fix
  if (!fix) return null
  if (fix.type === 'remove_media') {
    const without = <T>(items: T[]): T[] => (fix.index == null ? [] : items.filter((_, i) => i !== fix.index))
    if (target === null) {
      return { type: 'setBase', patch: { media: without(state.base.media) } }
    }
    const own = ownOf(state, target)
    const ids = own?.patch.media ?? state.base.media.map((m) => m.media_id)
    return {
      type: 'setOverride',
      account: target,
      override: { patch: { ...own?.patch, media: without(ids) }, options: own?.options ?? {} },
    }
  }
  if (fix.type === 'shorten_text') {
    if (target === null) return { focus: 'text', account: null, max: fix.max }
    const own = ownOf(state, target)
    if (own?.patch.text != null) return { focus: 'text', account: target, max: fix.max }
    return {
      focus: 'text',
      account: target,
      max: fix.max,
      open: {
        type: 'setOverride',
        account: target,
        override: { patch: { ...own?.patch, text: state.base.text }, options: own?.options ?? {} },
      },
    }
  }
  return null
}
