import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Button } from '@/components/ui/button'
import { useAccounts } from '@/features/accounts/queries'
import { isolate } from '@/i18n/bidi'
import type { UnsavedSnapshot } from './state'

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

  const texts = [snapshot.base.text, ...Object.values(snapshot.overrides).map((o) => o.patch.text ?? '')]
    .filter((x) => x !== '')
    .join('\n\n')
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
        <li>
          <span className="font-medium">{t('conflict.shared')}</span>
          <p dir="auto" className="whitespace-pre-wrap text-muted-foreground">
            {snapshot.base.text}
          </p>
        </li>
        {Object.entries(snapshot.overrides).map(([account, override]) => (
          <li key={account}>
            <span className="font-medium">{t('conflict.account', { name: name(account) })}</span>
            {override.patch.text && (
              <p dir="auto" className="whitespace-pre-wrap text-muted-foreground">
                {override.patch.text}
              </p>
            )}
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
