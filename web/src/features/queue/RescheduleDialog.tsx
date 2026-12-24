import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { ApiError, messageFor } from '@/api/errors'
import { ErrorText } from '@/components/kit/ErrorText'
import { ScheduleInput, resolveAmbiguous, toScheduleInput, type ScheduleValue } from '@/components/kit/ScheduleInput'
import { ViolationList, type Violation } from '@/components/kit/ViolationList'
import { Button } from '@/components/ui/button'
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog'
import { useAllAccounts } from '@/features/accounts/queries'
import { useClock } from '@/lib/clock'
import { useRescheduleJob } from './jobQueries'

interface RescheduleDialogProps {
  open: boolean
  onOpenChange: (open: boolean) => void
  jobId: string
  etag: string | null
  zone: string
  /** Shown under the title: the job's current time. */
  currentLabel: string
  /** Prefills the input; a calendar opening after a failed drop passes the dropped day. */
  initial?: ScheduleValue | null
  /** Violations to show at once, such as the ambiguity of a failed drop. */
  initialViolations?: Violation[]
  onMoved: (outcome: { moved: string[]; failed: string[] }) => void
}

/** The job page's reschedule form: a time in the preference zone, the ambiguity choice, and the result. */
export function RescheduleDialog(props: RescheduleDialogProps) {
  return (
    <Dialog open={props.open} onOpenChange={props.onOpenChange}>
      {props.open && <RescheduleDialogBody key={props.jobId} {...props} />}
    </Dialog>
  )
}

function RescheduleDialogBody({
  onOpenChange,
  jobId,
  etag,
  zone,
  currentLabel,
  initial,
  initialViolations,
  onMoved,
}: RescheduleDialogProps) {
  const { t } = useTranslation(['queue', 'common'])
  const clock = useClock()
  const accounts = useAllAccounts({ includeDisconnected: true })
  const reschedule = useRescheduleJob(jobId)
  const [at, setAt] = useState<ScheduleValue | null>(initial ?? null)
  const [problem, setProblem] = useState<{ violations?: Violation[]; message?: string } | null>(
    initialViolations && initialViolations.length > 0 ? { violations: initialViolations } : null,
  )
  const ambiguous = (problem?.violations ?? []).filter((v) => v.code === 'schedule_time_ambiguous')
  const move = (value: ScheduleValue) => {
    setProblem(null)
    reschedule.mutate(
      { etag, at: toScheduleInput(value) },
      {
        onSuccess: (outcome) => {
          onOpenChange(false)
          onMoved(outcome)
        },
        onError: (e) => {
          if (e instanceof ApiError && e.code === 'validation_failed' && e.violations.length > 0) {
            setProblem({ violations: e.violations as Violation[] })
          } else {
            setProblem({ message: messageFor(e) })
          }
        },
      },
    )
  }

  return (
    <DialogContent>
      <DialogHeader>
        <DialogTitle>{t('queue:reschedule.title')}</DialogTitle>
        <DialogDescription>{currentLabel}</DialogDescription>
      </DialogHeader>
      <ScheduleInput value={at} onChange={setAt} zone={zone} min={clock.now()} />
      {ambiguous.map((v, i) => {
        const params = (v.params ?? {}) as Record<string, string>
        return (
          <div
            key={i}
            role="group"
            aria-label={t('queue:reschedule.ambiguous')}
            className="flex flex-wrap items-center gap-2"
          >
            <span className="text-sm">{t('queue:reschedule.ambiguous')}</span>
            {[params.earliest_offset, params.latest_offset].map((offset) => (
              <Button
                key={offset}
                size="sm"
                variant="outline"
                onClick={() => {
                  const picked = resolveAmbiguous(params.local, offset)
                  setAt(picked)
                  move(picked)
                }}
              >
                {offset}
              </Button>
            ))}
          </div>
        )
      })}
      {problem?.violations && <ViolationList violations={problem.violations} accounts={accounts.data ?? []} />}
      <ErrorText error={problem?.message ?? null} />
      <DialogFooter>
        <Button
          variant="outline"
          onClick={() => {
            onOpenChange(false)
          }}
        >
          {t('common:actions.cancel')}
        </Button>
        <Button
          disabled={at === null || reschedule.isPending}
          onClick={() => {
            if (at) move(at)
          }}
        >
          {t('queue:reschedule.confirm')}
        </Button>
      </DialogFooter>
    </DialogContent>
  )
}
