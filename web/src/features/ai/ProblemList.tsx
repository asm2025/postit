import i18next from 'i18next'
import { useTranslation } from 'react-i18next'
import { ApiError, type ProblemViolation } from '@/api/errors'
import { ErrorText } from '@/components/kit/ErrorText'
import { agentText, type AgentMessage } from '@/i18n/agentText'

const translate = i18next.t.bind(i18next) as (key: string, params?: object) => string

function violationText(v: ProblemViolation): string {
  const params = v.params ?? {}
  if (v.code === 'agent_rule' && 'message' in params) return agentText(params.message as AgentMessage)
  return translate(`violations:${v.code}`, params)
}

/**
 * Why a provider request was refused: each `validation_failed` violation at its path (a custom
 * entry's paths point inside the pasted JSON), the one `field` problem the server names, or the
 * error's own message.
 */
export function ProblemList({ error, title }: { error: unknown; title?: string }) {
  const { t } = useTranslation('ai')
  if (error == null) return null
  if (error instanceof ApiError && error.code === 'validation_failed') {
    if (error.violations.length > 0) {
      return (
        <div role="alert" className="flex flex-col gap-1.5 text-sm text-destructive">
          <p className="font-medium">{title ?? t('add.problems')}</p>
          <ul className="flex flex-col gap-1 ps-4">
            {error.violations.map((v, i) => (
              <li key={i} className="list-disc">
                {v.path ? (
                  <>
                    <code dir="ltr" className="me-2 rounded bg-muted px-1 text-xs">
                      {v.path}
                    </code>
                  </>
                ) : null}
                <span>{violationText(v)}</span>
              </li>
            ))}
          </ul>
        </div>
      )
    }
    if (error.field === 'preset') return <ErrorText error={t('add.eitherOr')} />
  }
  return <ErrorText error={error} />
}
