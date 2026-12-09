import { LoaderCircle } from 'lucide-react'
import type { TFunction } from 'i18next'
import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { ApiError, messageFor } from '@/api/errors'
import { ErrorText } from '@/components/kit/ErrorText'
import { ViolationList, type Violation } from '@/components/kit/ViolationList'
import { Button } from '@/components/ui/button'
import { useAccess } from '@/workspace/useAccess'
import type { EmailDocument } from './blocks'
import { useTestSend } from './queries'

/** What a failed test send says, and whether it links to the account. */
function failure(error: unknown, t: TFunction<'email'>) {
  if (!(error instanceof ApiError)) return { message: messageFor(error) }
  switch (error.code) {
    case 'email_address_missing':
      return { message: t('testSend.addressMissing') }
    case 'live_publish_disabled':
      return { message: t('testSend.liveOff') }
    case 'test_send_refused':
      return {
        message: error.detail
          ? t('testSend.reason', { message: messageFor(error), code: error.detail })
          : messageFor(error),
      }
    case 'request_timeout':
      return { message: t('testSend.timeout') }
    case 'credentials_invalid':
      return { message: t('testSend.credentials'), account: true }
    case 'rate_limited':
      return { message: error.retryAfter ? t('testSend.wait', { seconds: error.retryAfter }) : messageFor(error) }
    default:
      return { message: messageFor(error) }
  }
}

/**
 * Sends the document as it stands (saved or not; finished blocks only) once to the signed-in user's own verified
 * address. The route allows up to 120 s, so the button stays busy and cannot be pressed again until it answers.
 * A delegate cannot send: the test goes to the owner's own address.
 */
export function TestSendButton({ account, doc }: { account: string; doc: EmailDocument }) {
  const { t } = useTranslation('email')
  const { own } = useAccess()
  const send = useTestSend(account)
  if (!own) return null

  const error = send.error
  const violations = error instanceof ApiError && error.code === 'validation_failed' ? error.violations : []
  const shown = error && violations.length === 0 ? failure(error, t) : null

  return (
    <div className="flex flex-col gap-2">
      <div>
        <Button
          type="button"
          variant="outline"
          disabled={send.isPending}
          onClick={() => {
            if (!send.isPending) send.mutate(doc)
          }}
        >
          {send.isPending && <LoaderCircle aria-hidden="true" className="animate-spin" />}
          {send.isPending ? t('testSend.sending') : t('testSend.send')}
        </Button>
      </div>
      {send.isSuccess && (
        <p role="status" className="text-sm">
          {t('testSend.sent')}
        </p>
      )}
      {shown && <ErrorText error={shown.message} />}
      {shown?.account && (
        <Link className="text-sm underline" to={`/accounts/${account}`}>
          {t('testSend.openAccount')}
        </Link>
      )}
      {violations.length > 0 && <ViolationList violations={violations as Violation[]} accounts={[]} />}
    </div>
  )
}
