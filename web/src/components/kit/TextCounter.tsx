import { useTranslation } from 'react-i18next'
import { useFormat } from '@/i18n/useFormat'
import { cn } from '@/lib/utils'

/** "{count} / {max}": a warning color past 90% of the limit, a danger color past it. It only informs. */
export function TextCounter({ count, max }: { count: number; max: number }) {
  const { t } = useTranslation('compose')
  const { number } = useFormat()
  const level = count > max ? 'danger' : count > max * 0.9 ? 'warning' : 'ok'
  return (
    <span
      aria-live="polite"
      data-level={level}
      dir="ltr"
      className={cn(
        'text-xs tabular-nums',
        level === 'ok' && 'text-muted-foreground',
        level === 'warning' && 'text-amber-600 dark:text-amber-400',
        level === 'danger' && 'font-semibold text-destructive',
      )}
    >
      {t('counter', { used: number(count), max: number(max) })}
    </span>
  )
}
