import { useTranslation } from 'react-i18next'
import { PlatformBadge } from '@/components/kit/PlatformBadge'
import { Badge } from '@/components/ui/badge'
import type { Account } from '@/features/accounts/queries'
import type { Platform } from '@/features/platforms/queries'
import { agentText } from '@/i18n/agentText'
import { useFormat } from '@/i18n/useFormat'
import { DeliveryActions } from './DeliveryActions'
import { TERMINAL, type Delivery } from './deliveryStates'

const KNOWN_CLASSES = [
  'retryable',
  'retry_after',
  'permanent',
  'needs_reconnect',
  'quota_exceeded',
  'ambiguous',
  'canceled',
] as const

/** One delivery: where it goes, how far it got, why it is waiting or failed, and what the user can do about it. */
export function DeliveryRow({
  delivery,
  deliveries,
  account,
  platform,
  zone,
}: {
  delivery: Delivery
  deliveries: readonly Delivery[]
  account: Account | undefined
  platform: Platform | undefined
  zone: string | undefined
}) {
  const { t } = useTranslation('queue')
  const { dateTime, zoned } = useFormat()
  const at = (iso: string) => (zone ? zoned(iso, zone) : dateTime(iso))
  const error = delivery.last_error
  const known = error !== undefined && error !== null && (KNOWN_CLASSES as readonly string[]).includes(error.class)
  const errorClass = known ? t(`errorClass.${error.class as (typeof KNOWN_CLASSES)[number]}`) : t('errorClass.unknown')
  const errorMessage = error?.message ? agentText(error.message) : undefined
  const direct = delivery.direct
  // A finished delivery has no next try, and one that went out (or was stopped) has no error left to explain.
  const finished = TERMINAL.includes(delivery.state)
  const showError = error && !['published', 'simulated', 'canceled'].includes(delivery.state)

  return (
    <li className="flex flex-col gap-2 rounded-xl border border-line p-3">
      <div className="flex flex-wrap items-center gap-3">
        <span className="flex items-center gap-2">
          {platform && <PlatformBadge platform={platform} size="sm" />}
          <bdi dir="auto" className="font-medium">
            {account?.display_name ?? delivery.account_id}
          </bdi>
        </span>
        <Badge variant="outline">{t(`deliveryState.${delivery.state}`)}</Badge>
        {delivery.remote_url && (
          <a href={delivery.remote_url} target="_blank" rel="noopener noreferrer" className="text-sm underline">
            {t('delivery.remote')}
          </a>
        )}
      </div>
      {delivery.parked_reason && (
        <p className="text-sm text-muted-foreground">
          {t(`parkReason.${delivery.parked_reason}`)}{' '}
          {delivery.resumes_at
            ? t('parkHint.resumes', { time: at(delivery.resumes_at) })
            : t(`parkHint.${delivery.parked_reason}`)}
        </p>
      )}
      {showError && (
        // A known class reads in words, or the agent's own message when it gave one; the code stays
        // for support in the tooltip. An unknown class without a message shows the code.
        <p className="text-sm text-destructive" title={error.code}>
          {errorMessage !== undefined
            ? t('delivery.error', { class: errorMessage })
            : known
              ? t('delivery.error', { class: errorClass })
              : t('delivery.errorCode', { class: errorClass, code: error.code })}
        </p>
      )}
      {delivery.next_attempt_at && !finished && (
        <p className="text-xs text-muted-foreground">{t('delivery.next', { time: at(delivery.next_attempt_at) })}</p>
      )}
      {delivery.tries > 1 && delivery.last_tried_at && (
        <p className="text-xs text-muted-foreground">
          {t('delivery.tried', { count: delivery.tries, time: at(delivery.last_tried_at) })}
        </p>
      )}
      {delivery.remote_publish_at && (
        <p className="text-xs text-muted-foreground">
          {t('delivery.nativeAt', { time: at(delivery.remote_publish_at) })}
        </p>
      )}
      {direct && (
        <p className="text-xs text-muted-foreground">
          {t('delivery.direct', {
            sent: direct.sent,
            audience: direct.audience,
            failed: direct.failed,
            bounced: direct.bounced,
            skipped: direct.skipped,
          })}
        </p>
      )}
      <DeliveryActions
        delivery={delivery}
        deliveries={deliveries}
        platformName={platform?.display_name ?? account?.platform ?? 'the platform'}
      />
    </li>
  )
}
