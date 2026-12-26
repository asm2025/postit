import { useTranslation } from 'react-i18next'
import { messageFor } from '@/api/errors'
import { ErrorText } from '@/components/kit/ErrorText'
import { NoticeList } from '@/components/kit/NoticeList'
import { ViolationList, type Violation } from '@/components/kit/ViolationList'
import { Button } from '@/components/ui/button'
import { useAllAccounts } from '@/features/accounts/queries'
import type { Validation } from './useValidation'

/** The "Check" button and what the check found. */
export function ValidationSection({
  validation,
  onFix,
}: {
  validation: {
    result: Validation | null
    check: () => Promise<Validation | null>
    checking: boolean
    error: unknown
    pausedSeconds: number
  }
  onFix: (target: string | null, violation: Violation) => void
}) {
  const { t } = useTranslation('compose')
  const accounts = useAllAccounts()
  const { result, checking, error, pausedSeconds } = validation
  return (
    <section aria-labelledby="check-title" className="flex flex-col gap-3">
      <div className="flex flex-wrap items-center gap-3">
        <h2 id="check-title" className="font-display text-lg font-semibold">
          {t('check.title')}
        </h2>
        <Button
          variant="outline"
          disabled={checking}
          onClick={() => {
            void validation.check()
          }}
        >
          {checking ? t('check.checking') : t('check.button')}
        </Button>
      </div>
      {pausedSeconds > 0 && (
        <p role="status" className="text-sm text-muted-foreground">
          {t('check.paused', { seconds: pausedSeconds })}
        </p>
      )}
      <ErrorText error={error ? messageFor(error) : null} />
      {result?.valid && (
        <p role="status" className="text-sm text-muted-foreground">
          {t('check.valid')}
        </p>
      )}
      {result && (
        <>
          <ViolationList
            violations={result.violations}
            targets={result.targets}
            accounts={accounts.data ?? []}
            onFix={onFix}
          />
          <NoticeList targets={result.targets} accounts={accounts.data ?? []} />
        </>
      )}
    </section>
  )
}
