import { TextCounter } from '@/components/kit/TextCounter'
import { countedText, measureText } from '@/components/kit/textMeasure'
import { useComposer } from './ComposerProvider'
import { useTargetInfo } from './useTargetInfo'

const limitKey = (rules: { max: number; measure: string; includes_link_and_tags?: boolean }) =>
  `${String(rules.max)}|${rules.measure}|${String(rules.includes_link_and_tags ?? false)}`

/**
 * The shared text against each distinct limit among the targets, the tightest first, with the platforms each limit
 * belongs to. When two accounts of one platform have different limits, the accounts' names are listed instead. A
 * target with its own text has its counter in its own tab.
 */
export function SharedCounters() {
  const { state } = useComposer()
  const targets = useTargetInfo()
  // Its own text is counted in its own tab: the shared text does not go to it.
  const counted = targets.filter(
    (info) =>
      info.format !== null &&
      !(info.account.id in state.overrides && state.overrides[info.account.id].patch.text !== undefined),
  )
  const limitsPerPlatform = new Map<string, Set<string>>()
  for (const info of counted) {
    if (!info.format) continue
    const keys = limitsPerPlatform.get(info.account.platform) ?? new Set<string>()
    keys.add(limitKey(info.format.text))
    limitsPerPlatform.set(info.account.platform, keys)
  }
  const groups = new Map<string, { max: number; used: number; names: string[] }>()
  for (const info of counted) {
    if (!info.format) continue
    const rules = info.format.text
    const key = limitKey(rules)
    const used = measureText(countedText(state.base, rules), rules.measure)
    const mixedLimits = (limitsPerPlatform.get(info.account.platform)?.size ?? 0) > 1
    const name = mixedLimits ? info.account.display_name : (info.descriptor?.display_name ?? info.account.display_name)
    const group = groups.get(key)
    if (group) {
      if (!group.names.includes(name)) group.names.push(name)
    } else {
      groups.set(key, { max: rules.max, used, names: [name] })
    }
  }
  const sorted = [...groups.values()].sort((a, b) => a.max - b.max)
  if (sorted.length === 0) return null
  return (
    <>
      {sorted.map((g) => (
        <span key={`${String(g.max)}-${g.names.join()}`} className="flex items-baseline gap-1.5">
          <TextCounter count={g.used} max={g.max} />
          <span className="text-xs text-muted-foreground">
            <bdi dir="auto">{g.names.join(', ')}</bdi>
          </span>
        </span>
      ))}
    </>
  )
}
