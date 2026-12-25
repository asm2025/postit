import { useMemo } from 'react'
import { countedText, measureText } from '@/components/kit/textMeasure'
import { useAllAccounts, type Account } from '@/features/accounts/queries'
import { useMediaItems } from '@/features/media/queries'
import { usePlatforms } from '@/features/platforms/queries'
import { useComposer } from './ComposerProvider'
import { selectedFormat, type Descriptor, type FormatSpec } from './formats'
import type { ComposerState } from './state'

export interface TargetInfo {
  account: Account
  descriptor: Descriptor | undefined
  format: FormatSpec | null
  /** What goes out to this account: its own text, link, and tags where it has them, else the shared post's. */
  effective: { text: string; link: string | null; tags: string[]; mediaIds: string[] }
  /** The length of the effective text under the format's own measure, and its limit. */
  count: { used: number; max: number } | null
}

export function effectiveFor(state: ComposerState, account: string) {
  const own = account in state.overrides ? state.overrides[account].patch : {}
  return {
    text: own.text ?? state.base.text,
    link: own.link === undefined ? state.base.link : own.link,
    tags: own.tags ?? state.base.tags,
    mediaIds: own.media ?? state.base.media.map((m) => m.media_id),
  }
}

/** Each targeted account with its agent, the format its post would take, and how long its text is against that format. */
export function useTargetInfo(): TargetInfo[] {
  const { state } = useComposer()
  const accounts = useAllAccounts()
  const platforms = usePlatforms()
  const allMedia = useMediaItems(state.base.media.map((m) => m.media_id))

  return useMemo(() => {
    const out: TargetInfo[] = []
    for (const id of state.targets) {
      const account = accounts.data?.find((a) => a.id === id)
      if (!account) continue
      const platform = platforms.data?.find((p) => p.platform === account.platform)
      // The account's own limits replace the platform's when its check saved some.
      const descriptor = platform && account.formats ? { ...platform, formats: account.formats } : platform
      const effective = effectiveFor(state, id)
      const options = id in state.overrides ? state.overrides[id].options : {}
      const media = allMedia.filter((m) => effective.mediaIds.includes(m.id))
      const format = descriptor ? selectedFormat(descriptor, options, media) : null
      const count = format
        ? {
            used: measureText(countedText(effective, format.text), format.text.measure),
            max: format.text.max,
          }
        : null
      out.push({ account, descriptor, format, effective, count })
    }
    return out
  }, [state, accounts.data, platforms.data, allMedia])
}
