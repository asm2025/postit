import { useTranslation } from 'react-i18next'
import { PlatformBadge } from '@/components/kit/PlatformBadge'
import { Badge } from '@/components/ui/badge'
import type { Account } from '@/features/accounts/queries'
import type { Platform } from '@/features/platforms/queries'
import { useFormat } from '@/i18n/useFormat'
import { DeliveryActions } from './DeliveryActions'
import type { Delivery } from './deliveryStates'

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
  const { dateTime, date } = useFormat()
  const at = (iso: string) =>
    zone ? date(iso, { dateStyle: 'medium', timeStyle: 'short', timeZone: zone }) : dateTime(iso)
  const error = delivery.last_error
  const errorClass =
    error && (KNOWN_CLASSES as readonly string[]).includes(error.class)
      ? t(`errorClass.${error.class as (typeof KNOWN_CLASSES)[number]}`)
      : t('errorClass.unknown')
  const direct = delivery.direct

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
          {t(`parkReason.${delivery.parked_reason}`)} {t(`parkHint.${delivery.parked_reason}`)}
        </p>
      )}
      {error && (
        <p className="text-sm text-destructive">{t('delivery.error', { class: errorClass, code: error.code })}</p>
      )}
      {delivery.next_attempt_at && (
        <p className="text-xs text-muted-foreground">{t('delivery.next', { time: at(delivery.next_attempt_at) })}</p>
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
      <DeliveryActions delivery={delivery} deliveries={deliveries} />
    </li>
  )
}
