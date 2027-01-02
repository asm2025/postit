import i18next from 'i18next'
import { useTranslation } from 'react-i18next'
import type { components } from '@/api/schema'
import { Button } from '@/components/ui/button'
import type { Account } from '@/features/accounts/queries'
import { usePlatforms } from '@/features/platforms/queries'
import { keptCount } from '@/features/compose/fixes'
import { agentText, type AgentMessage } from '@/i18n/agentText'
import { useFormat } from '@/i18n/useFormat'
import { PlatformBadge } from './PlatformBadge'

export type Violation = components['schemas']['Violation']
type TargetReport = components['schemas']['TargetReportDto']

const translate = i18next.t.bind(i18next) as (key: string, options?: Record<string, unknown>) => string

/** A local date-time with no zone or offset, as the schedule violations carry it. */
const LOCAL_TIME = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2})?$/

interface Props {
  /** Problems with the whole post or its schedule. */
  violations: readonly Violation[]
  /** One report per target. */
  targets?: readonly TargetReport[]
  accounts: readonly Pick<Account, 'id' | 'display_name' | 'platform'>[]
  /** Called for a fix the user can apply here: `target` is the account, or null for the shared post. */
  onFix?: (target: string | null, violation: Violation) => void
}

/** The label of the field a violation points at, when its path names one. */
function fieldLabel(path: string | null | undefined): string | null {
  if (!path) return null
  if (path === 'text' || path === 'link' || path === 'tags') return translate(`compose:field.${path}`)
  const media = /^media\[(\d+)\]$/.exec(path)
  if (media) return translate('compose:field.media', { n: Number(media[1]) + 1 })
  const option = /^options\.(.+)$/.exec(path)
  if (option) return translate('compose:field.option', { name: option[1] })
  return null
}

function Line({
  violation,
  target,
  onFix,
}: {
  violation: Violation
  target: string | null
  onFix?: (target: string | null, violation: Violation) => void
}) {
  const { t } = useTranslation('compose')
  const { number, date } = useFormat()
  const params = { ...(violation.params ?? {}) } as Record<string, unknown>
  // A schedule problem names a wall-clock time in the zone it was read in (`2027-03-14T02:30:00`). It is shown as
  // that same wall-clock time, formatted in UTC so the browser's own zone (whose clocks may skip it too) cannot move it.
  if (typeof params.local === 'string' && LOCAL_TIME.test(params.local)) {
    params.local = date(`${params.local}Z`, { dateStyle: 'medium', timeStyle: 'short', timeZone: 'UTC' })
  }
  // `lists` is the option's wire name; the audience picker calls it a contact list.
  const noList = violation.code === 'option_required' && violation.path === 'options.lists'
  const message = noList
    ? translate('email:audience.listsRequired')
    : violation.code === 'agent_rule' && params.message
      ? agentText(params.message as AgentMessage)
      : translate(`violations:${violation.code}`, {
          ...params,
          ...(violation.code === 'text_too_long' && params.measure === 'bytes' ? { context: 'bytes' } : {}),
        })
  const label = noList ? null : fieldLabel(violation.path)
  const fix = violation.fix
  return (
    <li className="flex flex-wrap items-center gap-x-3 gap-y-1 text-sm">
      <span>
        {label && <span className="font-medium">{label}: </span>}
        {message}
      </span>
      {fix?.type === 'shorten_text' && onFix && (
        <Button
          size="sm"
          variant="outline"
          onClick={() => {
            onFix(target, violation)
          }}
        >
          {t('fix.shorten', { max: number(fix.max) })}
        </Button>
      )}
      {fix?.type === 'remove_media' && onFix && (
        <Button
          size="sm"
          variant="outline"
          onClick={() => {
            onFix(target, violation)
          }}
        >
          {fix.index != null
            ? t('fix.removeMedia')
            : keptCount(violation) !== null
              ? t('fix.keepFirstMedia', { count: keptCount(violation) ?? 0 })
              : t('fix.removeAllMedia')}
        </Button>
      )}
      {fix?.type === 'fit' && (
        <span className="text-xs text-muted-foreground">{t('fix.fit', { aspect: fix.aspect })}</span>
      )}
      {fix?.type === 'trim' && (
        <span className="text-xs text-muted-foreground">{t('fix.trim', { seconds: number(fix.max_ms / 1000) })}</span>
      )}
    </li>
  )
}

/** What is wrong with a post: schedule problems first, then one group per target under its platform and account. */
export function ViolationList({ violations, targets = [], accounts, onFix }: Props) {
  const { t } = useTranslation('compose')
  const platforms = usePlatforms()
  const groups = targets.filter((r) => r.violations.length > 0)
  if (violations.length === 0 && groups.length === 0) return null
  return (
    <div className="flex flex-col gap-3" role="group" aria-label={t('problems')}>
      {violations.length > 0 && (
        <ul className="flex flex-col gap-1.5">
          {violations.map((v, i) => (
            <Line key={i} violation={v} target={null} onFix={onFix} />
          ))}
        </ul>
      )}
      {groups.map((report) => {
        const account = accounts.find((a) => a.id === report.account_id)
        const platform = account ? platforms.data?.find((p) => p.platform === account.platform) : undefined
        return (
          <section key={report.account_id} className="flex flex-col gap-1.5">
            <h3 className="flex items-center gap-2 text-sm font-semibold">
              {platform && <PlatformBadge platform={platform} size="sm" showName={false} />}
              <bdi dir="auto">{account?.display_name ?? t('unknownAccount')}</bdi>
            </h3>
            <ul className="flex flex-col gap-1.5 ps-1">
              {report.violations.map((v, i) => (
                <Line key={i} violation={v} target={report.account_id} onFix={onFix} />
              ))}
            </ul>
          </section>
        )
      })}
    </div>
  )
}
