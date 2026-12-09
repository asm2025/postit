import { useMutation } from '@tanstack/react-query'
import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { useApi } from '@/api/ApiContext'
import { unwrap } from '@/api/client'
import { ApiError } from '@/api/errors'
import type { components } from '@/api/schema'
import { ErrorText } from '@/components/kit/ErrorText'
import { FormField } from '@/components/kit/FormField'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import type enDns from '@/i18n/en-US/dns.json'

type Finding = components['schemas']['DomainFinding']
type Status = Finding['status']

const TONE: Record<Status, string> = {
  ok: 'bg-emerald-100 text-emerald-900 dark:bg-emerald-950 dark:text-emerald-200',
  weak: 'bg-warn-bg text-warn-text',
  missing: 'bg-destructive/10 text-destructive dark:bg-destructive/20',
  unknown: 'bg-muted text-muted-foreground',
}

/** The catalog key of a finding: `dkim_unknown` reads one way with no selector sent and another when the lookup failed. */
function catalogKey(code: Finding['code'], sentSelector: boolean): keyof typeof enDns.finding {
  if (code === 'dkim_unknown') return sentSelector ? 'dkim_unknown_failed' : 'dkim_unknown_no_selector'
  return code
}

/** The sending domain's SPF, DKIM, and DMARC records as the server finds them, with what to add for each. */
export function DnsCheck({ accountId }: { accountId: string }) {
  const { t } = useTranslation('dns')
  const api = useApi()
  const [selector, setSelector] = useState('')
  const check = useMutation({
    mutationFn: async (sent: string) => ({
      sent: sent !== '',
      response: await unwrap(
        api.GET('/api/v1/accounts/{id}/dns-check', {
          params: { path: { id: accountId }, query: sent === '' ? {} : { dkim_selector: sent } },
        }),
      ),
    }),
  })

  const error = check.error instanceof ApiError ? check.error : null
  const badSelector = error?.status === 422 && error.field === 'dkim_selector'
  const waiting = error?.code === 'rate_limited' ? error : null

  return (
    <section aria-labelledby="dns-title" className="flex max-w-lg flex-col gap-4">
      <h2 id="dns-title" className="font-display text-xl font-semibold">
        {t('title')}
      </h2>
      <p className="text-sm text-muted-foreground">{t('intro')}</p>
      <FormField label={t('selector.label')}>
        <Input
          dir="ltr"
          value={selector}
          maxLength={63}
          autoComplete="off"
          spellCheck={false}
          aria-invalid={badSelector || undefined}
          aria-describedby="dns-selector-note"
          onChange={(e) => {
            setSelector(e.target.value)
            if (badSelector) check.reset()
          }}
        />
      </FormField>
      <p
        id="dns-selector-note"
        className={`-mt-2 text-sm ${badSelector ? 'text-destructive' : 'text-muted-foreground'}`}
      >
        {badSelector ? t('selector.invalid') : t('selector.help')}
      </p>
      <div>
        <Button
          variant="outline"
          disabled={check.isPending}
          onClick={() => {
            check.mutate(selector.trim())
          }}
        >
          {check.isPending ? t('checking') : t('check')}
        </Button>
      </div>
      {waiting && (
        <p role="alert" className="text-sm text-destructive">
          {t('wait', { seconds: waiting.retryAfter ?? 60 })}
        </p>
      )}
      {check.isError && !badSelector && !waiting && <ErrorText error={check.error} />}
      {check.data && (
        <ul className="flex flex-col gap-3">
          {check.data.response.findings.map((f) => {
            const key = catalogKey(f.code, check.data.sent)
            return (
              <li key={f.record} className="flex flex-col gap-1 rounded-lg border border-line p-3 text-sm">
                <div className="flex items-center gap-2">
                  <span className="font-semibold">{t(`record.${f.record}`)}</span>
                  <Badge className={TONE[f.status]}>{t(`status.${f.status}`)}</Badge>
                </div>
                <p className="font-medium">{t(`finding.${key}.title`)}</p>
                <p className="text-muted-foreground">{t(`finding.${key}.guidance`)}</p>
              </li>
            )
          })}
        </ul>
      )}
    </section>
  )
}
