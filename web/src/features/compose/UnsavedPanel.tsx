import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Button } from '@/components/ui/button'
import { useAccounts } from '@/features/accounts/queries'
import { isolate } from '@/i18n/bidi'
import type { PostOverride, UnsavedSnapshot } from './state'

/** The fields a change holds besides its text, named the way the composer labels them. */
const OTHER_FIELDS = ['link', 'tags', 'media', 'campaign_id', 'disclose_ai_generated'] as const
type Other = (typeof OTHER_FIELDS)[number]

function otherFields(change: Partial<Record<Other, unknown>>): Other[] {
  return OTHER_FIELDS.filter((k) => k in change && change[k] !== undefined)
}

/** The unsaved work a conflict or a forced switch kept: what it holds, with a way to put it back or copy the text. */
export function UnsavedPanel({
  snapshot,
  restored,
  onReapply,
  onDismiss,
}: {
  snapshot: UnsavedSnapshot
  /** Kept from an earlier visit rather than from a conflict. */
  restored?: boolean
  onReapply: () => void
  onDismiss: () => void
}) {
  const { t } = useTranslation('compose')
  const accounts = useAccounts({ page: 1, pageSize: 100 })
  const [copied, setCopied] = useState(false)
  const name = (id: string) => isolate(accounts.data?.data.find((a) => a.id === id)?.display_name ?? '…')

  const texts = [snapshot.base.text ?? '', ...Object.values(snapshot.overrides).map((o) => o.patch.text ?? '')]
    .filter((x) => x !== '')
    .join('\n\n')
  const also = (change: Partial<Record<Other, unknown>>) => {
    const fields = otherFields(change)
    return fields.length === 0 ? null : (
      <p className="text-muted-foreground">
        {t('conflict.also', { fields: fields.map((f) => t(`conflict.fields.${f}`)).join(', ') })}
      </p>
    )
  }
  const sharedChanged = snapshot.base.text !== undefined || otherFields(snapshot.base).length > 0 || snapshot.targets

  const copy = () => {
    void navigator.clipboard.writeText(texts).then(() => {
      setCopied(true)
    })
  }

  return (
    <section
      aria-labelledby="unsaved-title"
      className="flex flex-col gap-3 rounded-xl border border-amber-500/60 bg-raised p-4"
    >
      <div>
        <h2 id="unsaved-title" className="font-display text-lg font-semibold">
          {t('conflict.title')}
        </h2>
        <p className="text-sm text-muted-foreground">{restored ? t('conflict.restored') : t('conflict.body')}</p>
      </div>
      <ul className="flex flex-col gap-2 text-sm">
        {sharedChanged && (
          <li>
            <span className="font-medium">{t('conflict.shared')}</span>
            {snapshot.base.text !== undefined && (
              <p dir="auto" className="whitespace-pre-wrap text-muted-foreground">
                {snapshot.base.text}
              </p>
            )}
            {also(snapshot.base)}
            {snapshot.targets && <p className="text-muted-foreground">{t('conflict.targets')}</p>}
          </li>
        )}
        {Object.entries(snapshot.overrides).map(([account, override]) => (
          <li key={account}>
            <span className="font-medium">{t('conflict.account', { name: name(account) })}</span>
            {override.patch.text && (
              <p dir="auto" className="whitespace-pre-wrap text-muted-foreground">
                {override.patch.text}
              </p>
            )}
            {also(override.patch as Partial<Record<Other, unknown>> & PostOverride)}
          </li>
        ))}
        {snapshot.removed.map((account) => (
          <li key={account} className="text-muted-foreground">
            {t('conflict.removed', { name: name(account) })}
          </li>
        ))}
      </ul>
      <div className="flex flex-wrap items-center gap-2">
        <Button onClick={onReapply}>{t('conflict.reapply')}</Button>
        <Button variant="outline" onClick={copy}>
          {t('conflict.copy')}
        </Button>
        <Button variant="ghost" onClick={onDismiss}>
          {t('conflict.dismiss')}
        </Button>
        {copied && (
          <span role="status" className="text-sm text-muted-foreground">
            {t('conflict.copied')}
          </span>
        )}
      </div>
    </section>
  )
}
