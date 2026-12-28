import { useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { ApiError, messageFor } from '@/api/errors'
import type { components } from '@/api/schema'
import { Checkbox } from '@/components/ui/checkbox'
import { ErrorText } from '@/components/kit/ErrorText'
import { PlatformBadge } from '@/components/kit/PlatformBadge'
import {
  ScheduleInput,
  resolveAmbiguous,
  scheduleInstant,
  toScheduleInput,
  type ScheduleValue,
} from '@/components/kit/ScheduleInput'
import { NoticeLines, type PostNotice } from '@/components/kit/NoticeList'
import { ViolationList, type Violation } from '@/components/kit/ViolationList'
import { parseSchema } from '@/components/kit/schema'
import { Button } from '@/components/ui/button'
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog'
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group'
import { Switch } from '@/components/ui/switch'
import { useAllAccounts, type Account } from '@/features/accounts/queries'
import { isPast } from '@/features/calendar/moves'
import { useComposer } from '@/features/compose/ComposerProvider'
import { usePublishOptions } from '@/features/compose/queries'
import { TimeZoneSetting } from '@/features/me/TimeZoneSetting'
import { browserZone, effectiveZone } from '@/features/me/timeZones'
import { usePreferences } from '@/features/me/usePreferences'
import { usePlatforms } from '@/features/platforms/queries'
import { agentText } from '@/i18n/agentText'
import { useFormat } from '@/i18n/useFormat'
import { useClock } from '@/lib/clock'
import { isYmd } from '@/lib/zone'
import { useAccess } from '@/workspace/useAccess'
import { usePublish, usePublishCheck, type PublishJob } from './queries'

type TargetReport = components['schemas']['TargetReportDto']
type SmallerCopy = components['schemas']['SmallerCopyDto']

const SLOT_START = /^(\d{4}-\d{2}-\d{2})T([01]\d|2[0-3]):[0-5]\d$/

/** A calendar slot (`YYYY-MM-DDTHH:MM`) as a time to schedule at, or null when it is malformed or has passed. */
function slotStart(
  raw: string | null | undefined,
  zone: string,
  nowMs: number,
): { local: string; zone: string } | null {
  if (!raw) return null
  const match = SLOT_START.exec(raw)
  if (!match || !isYmd(match[1])) return null
  const at = { local: `${raw}:00`, zone }
  return isPast(at, nowMs) ? null : at
}

/** The photos whose notice the summary shows, for the chosen accounts. */
function smallerCopiesShown(reports: ReadonlyMap<string, TargetReport>, chosen: readonly Account[]): SmallerCopy[] {
  const photos: SmallerCopy[] = []
  for (const account of chosen) {
    const seen = new Set<string>()
    for (const notice of reports.get(account.id)?.notices ?? []) {
      if ((notice.code as string) !== 'image_will_shrink') continue
      const media = (notice.params as Record<string, unknown> | undefined)?.media_id
      if (typeof media === 'string' && !seen.has(media)) {
        seen.add(media)
        photos.push({ account_id: account.id, media_id: media })
      }
    }
  }
  return photos
}

/** One account in the summary: where it goes, in what format, what the user agreed to, and a warning if it already went. */
function SummaryRow({
  account,
  format,
  alreadyAt,
  options,
  notices,
}: {
  account: Account
  format: string | null | undefined
  alreadyAt: string | null
  options: Record<string, unknown>
  notices?: readonly PostNotice[]
}) {
  const { t } = useTranslation('publish')
  const { date } = useFormat()
  const platforms = usePlatforms()
  const platform = platforms.data?.find((p) => p.platform === account.platform)
  const schema = usePublishOptions(account.id)
  const consents = (schema.data ? parseSchema(schema.data) : []).filter(
    (f) => f.consentText && options[f.name] === true,
  )
  return (
    <li className="flex flex-col gap-1 text-sm">
      <span className="flex flex-wrap items-center gap-2">
        {platform && <PlatformBadge platform={platform} size="sm" />}
        <bdi dir="auto" className="font-medium">
          {account.display_name}
        </bdi>
        {format && <span className="text-muted-foreground">{t(`format.${format as 'text'}`)}</span>}
      </span>
      <NoticeLines notices={notices} platform={platform?.display_name} />
      {consents.map((f) => (
        <span key={f.name} className="text-xs text-muted-foreground">
          {t('summary.consent', { account: account.display_name, text: f.consentText ? agentText(f.consentText) : '' })}
        </span>
      ))}
      {alreadyAt && (
        <span role="alert" className="text-xs text-destructive">
          {t('summary.already', { account: account.display_name, date: date(alreadyAt) })}
        </span>
      )}
    </li>
  )
}

/**
 * Publishing a saved post: when, to which accounts, a check of exactly that, a summary of what will happen, and a
 * tick before anything goes out for real. A test run needs only `edit`; a live run needs `publish`.
 */
export function PublishDialog({
  open,
  onOpenChange,
  onPublished,
  startAt,
}: {
  open: boolean
  onOpenChange: (open: boolean) => void
  /** Called with the job once the server has taken the request. */
  onPublished: (job: PublishJob) => void
  /** A calendar slot (`YYYY-MM-DDTHH:MM`) to start on "Later" with, read once when the dialog opens. */
  startAt?: string | null
}) {
  const { t } = useTranslation(['publish', 'common'])
  const clock = useClock()
  const access = useAccess()
  const composer = useComposer()
  const { state } = composer
  const postId = state.postId ?? ''
  const prefs = usePreferences()
  const accounts = useAllAccounts()
  const platforms = usePlatforms()
  const publish = usePublish(postId)
  const canLive = access.atLeast('publish')

  const targetable = useMemo(
    () =>
      state.targets.flatMap((id) => {
        const account = accounts.data?.find((a) => a.id === id)
        return account && access.inLimit(id) ? [account] : []
      }),
    [state.targets, accounts.data, access],
  )
  const [unticked, setUnticked] = useState<string[]>([])
  const chosen = targetable.filter((a) => !unticked.includes(a.id))
  const [when, setWhen] = useState<'now' | 'later'>('now')
  const [picked, setAt] = useState<ScheduleValue | null>(null)
  const [slotRead, setSlotRead] = useState(false)
  const [native, setNative] = useState(false)
  const [dryRun, setDryRun] = useState(!canLive)
  const [confirmed, setConfirmed] = useState(false)
  const [problem, setProblem] = useState<{ violations?: Violation[]; message?: string; locked?: boolean } | null>(null)
  const dry = dryRun || !canLive

  const savedZone = prefs.data?.timezone ?? null
  const browser = browserZone()
  // No zone saved yet, the picker shows the browser's zone (`TimeZoneSetting`), so a time is read
  // in that zone too: the zone the person sees is the zone the time means. A saved UTC is a choice.
  const prefilled = prefs.data !== undefined && savedZone === null
  const zone = effectiveZone(savedZone, browser)
  // The slot from the calendar is read once per opening, in the zone in force, after the preferences settle: a
  // later URL change or zone save must not move a time the user has already edited.
  if (!open && slotRead) setSlotRead(false)
  if (!slotRead && open && !prefs.isPending) {
    setSlotRead(true)
    const start = slotStart(startAt, zone, clock.now())
    if (start) {
      setWhen('later')
      setAt(start)
    }
  }
  // A time is read in the zone in force now: saving another zone in this dialog moves it with the inputs.
  const at = useMemo<ScheduleValue | null>(
    () => (picked && 'local' in picked ? { local: picked.local, zone } : picked),
    [picked, zone],
  )
  // Once shown, the picker stays for this dialog: saving a zone must not hide the zone in force.
  const [showZone, setShowZone] = useState(false)
  if (prefilled && !showZone) setShowZone(true)

  const nativeFits = (account: Account) => {
    const descriptor = platforms.data?.find((p) => p.platform === account.platform)
    const when_ = scheduleInstant(at)
    if (!descriptor?.native_schedule || !descriptor.capabilities.includes('native_scheduler') || when_ === null) {
      return false
    }
    const lead = (when_ - clock.now()) / 1000
    return lead >= descriptor.native_schedule.min_lead_secs && lead <= descriptor.native_schedule.max_lead_secs
  }
  const nativeOffered =
    when === 'later' &&
    chosen.some((a) => {
      const d = platforms.data?.find((p) => p.platform === a.platform)
      return d?.native_schedule && d.capabilities.includes('native_scheduler')
    })
  const useNative = nativeOffered && native

  const request = useMemo(() => {
    if (!open || prefs.isPending || chosen.length === 0 || (when === 'later' && at === null)) return null
    return {
      targets: chosen.map((a) => a.id),
      native_schedule: useNative,
      ...(when === 'later' && at ? { at: toScheduleInput(at) } : {}),
    }
  }, [open, prefs.isPending, chosen, when, at, useNative])
  const check = usePublishCheck(postId, request, state.etag)
  const reports = new Map((check.result?.targets ?? []).map((r) => [r.account_id, r]))
  const shownCopies = smallerCopiesShown(reports, chosen)
  // The tick confirms exactly what the dialog shows: changing the targets, the time, the native switch, the test run,
  // the post's version, or the photos shown as smaller copies asks again, even when the change is undone.
  const confirmKey = JSON.stringify([request, dry, state.etag, shownCopies])
  const [confirmedKey, setConfirmedKey] = useState(confirmKey)
  if (confirmedKey !== confirmKey) {
    setConfirmedKey(confirmKey)
    setConfirmed(false)
  }

  const ambiguous = (check.result?.violations ?? []).filter((v) => v.code === 'schedule_time_ambiguous')
  const ready = check.current && check.result?.valid === true && request !== null
  const liveNeedsTick = !dry
  const canSubmit = ready && !publish.isPending && (!liveNeedsTick || confirmed)

  const reopenAfterConflict = async () => {
    // Someone changed the post under the dialog: show their version and ask again on its new ETag.
    try {
      await composer.reload()
      setConfirmed(false)
    } catch (e) {
      setProblem({ message: messageFor(e) })
    }
  }

  const submit = () => {
    if (!request) return
    setProblem(null)
    publish.mutate(
      {
        etag: state.etag,
        body: {
          ...request,
          dry_run: dry,
          ...(dry ? {} : { confirm: true, ...(shownCopies.length > 0 ? { smaller_copies: shownCopies } : {}) }),
        },
      },
      {
        onSuccess: (job) => {
          onPublished(job)
          onOpenChange(false)
        },
        onError: (e) => {
          if (e instanceof ApiError && e.code === 'version_conflict') {
            setProblem({ message: t('publish:conflict') })
            void reopenAfterConflict()
          } else if (e instanceof ApiError && e.code === 'validation_failed' && e.violations.length > 0) {
            setProblem({ violations: e.violations as Violation[] })
          } else if (e instanceof ApiError && e.code === 'post_locked') {
            setProblem({ locked: true })
          } else if (e instanceof ApiError && e.code === 'smaller_copies_not_confirmed') {
            if (e.check) check.accept(e.check, request, state.etag)
            setConfirmed(false)
            setProblem({ message: messageFor(e) })
          } else {
            setProblem({ message: messageFor(e) })
          }
        },
      },
    )
  }

  const submitLabel = publish.isPending
    ? t('publish:submit.busy')
    : dry
      ? t('publish:submit.dry')
      : when === 'later'
        ? t('publish:submit.later')
        : t('publish:submit.now')

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-h-[90vh] max-w-2xl overflow-y-auto">
        <DialogHeader>
          <DialogTitle>{t('publish:title')}</DialogTitle>
          <DialogDescription>{t('publish:description')}</DialogDescription>
        </DialogHeader>

        <fieldset className="flex flex-col gap-3">
          <legend className="mb-1 text-sm font-medium">{t('publish:when.label')}</legend>
          <RadioGroup
            aria-label={t('publish:when.label')}
            value={when}
            onValueChange={(v) => {
              setWhen(v as 'now' | 'later')
            }}
            className="flex flex-wrap gap-4"
          >
            <label className="flex items-center gap-2 text-sm">
              <RadioGroupItem value="now" />
              {t('publish:when.now')}
            </label>
            <label className="flex items-center gap-2 text-sm">
              <RadioGroupItem value="later" />
              {t('publish:when.later')}
            </label>
          </RadioGroup>
          {when === 'later' && (
            <div className="flex flex-col gap-3">
              {showZone && <TimeZoneSetting />}
              <ScheduleInput value={at} onChange={setAt} zone={zone} min={clock.now()} />
              {nativeOffered && (
                <div className="flex flex-col gap-2">
                  <label className="flex items-center gap-2 text-sm">
                    <Switch checked={native} onCheckedChange={setNative} />
                    {t('publish:native.switch')}
                  </label>
                  {native && (
                    <ul className="flex flex-col gap-0.5 text-xs text-muted-foreground">
                      {chosen.map((a) => {
                        const d = platforms.data?.find((p) => p.platform === a.platform)
                        return (
                          <li key={a.id}>
                            <bdi dir="auto">{a.display_name}</bdi>:{' '}
                            {nativeFits(a)
                              ? t('publish:native.held', { platform: d?.display_name ?? a.platform })
                              : t('publish:native.sent')}
                          </li>
                        )
                      })}
                    </ul>
                  )}
                </div>
              )}
            </div>
          )}
        </fieldset>

        <label className="flex items-center gap-2 text-sm">
          <Switch checked={dry} disabled={!canLive} onCheckedChange={setDryRun} />
          {t('publish:dryRun.switch')}
        </label>
        {!canLive && <p className="text-xs text-muted-foreground">{t('publish:dryRun.locked')}</p>}

        <fieldset className="flex flex-col gap-1.5">
          <legend className="mb-1 text-sm font-medium">{t('publish:targets.label')}</legend>
          {targetable.map((a) => (
            <label key={a.id} className="flex items-center gap-2 text-sm">
              <Checkbox
                checked={!unticked.includes(a.id)}
                onCheckedChange={(on) => {
                  setUnticked(on === true ? unticked.filter((x) => x !== a.id) : [...unticked, a.id])
                }}
              />
              <bdi dir="auto">{a.display_name}</bdi>
            </label>
          ))}
          {chosen.length === 0 && <p className="text-xs text-destructive">{t('publish:targets.pickOne')}</p>}
        </fieldset>

        {check.pausedSeconds > 0 && (
          <p role="status" className="text-sm text-muted-foreground">
            {t('publish:paused', { seconds: check.pausedSeconds })}
          </p>
        )}
        {request !== null && check.checking && (
          <p role="status" className="text-sm text-muted-foreground">
            {t('publish:checking')}
          </p>
        )}
        <ErrorText error={check.error ? messageFor(check.error) : null} />
        {check.result && check.current && (
          <>
            {ambiguous.map((v, i) => {
              const params = (v.params ?? {}) as Record<string, string>
              return (
                <div
                  key={i}
                  role="group"
                  aria-label={t('publish:ambiguous')}
                  className="flex flex-wrap items-center gap-2"
                >
                  <span className="text-sm">{t('publish:ambiguous')}</span>
                  {[params.earliest_offset, params.latest_offset].map((offset) => (
                    <Button
                      key={offset}
                      type="button"
                      size="sm"
                      variant="outline"
                      onClick={() => {
                        setAt(resolveAmbiguous(params.local, offset))
                      }}
                    >
                      {offset}
                    </Button>
                  ))}
                </div>
              )
            })}
            <ViolationList
              violations={check.result.violations}
              targets={check.result.targets}
              accounts={accounts.data ?? []}
            />
          </>
        )}

        {chosen.length > 0 && (
          <section aria-label={t('publish:summary.title')} className="flex flex-col gap-2">
            <h3 className="text-sm font-semibold">{t('publish:summary.title')}</h3>
            <ul className="flex flex-col gap-2">
              {chosen.map((a) => {
                const last = state.lastPublished.find((l) => l.account_id === a.id && l.post_version === state.version)
                return (
                  <SummaryRow
                    key={a.id}
                    account={a}
                    format={reports.get(a.id)?.format}
                    alreadyAt={last?.published_at ?? null}
                    options={a.id in state.overrides ? state.overrides[a.id].options : {}}
                    notices={reports.get(a.id)?.notices}
                  />
                )
              })}
            </ul>
          </section>
        )}

        {liveNeedsTick && (
          <label className="flex items-start gap-2 text-sm">
            <Checkbox
              className="mt-0.5"
              checked={confirmed}
              onCheckedChange={(on) => {
                setConfirmed(on === true)
              }}
            />
            {t('publish:confirm', { count: chosen.length })}
          </label>
        )}

        {problem?.violations && <ViolationList violations={problem.violations} accounts={accounts.data ?? []} />}
        {problem?.message && (
          <p role="alert" className="text-sm text-destructive">
            {problem.message}
          </p>
        )}
        {problem?.locked && (
          <p role="alert" className="text-sm text-destructive">
            {t('publish:locked')}{' '}
            <Link to={`/queue?post=${postId}`} className="underline">
              {t('publish:queue')}
            </Link>
          </p>
        )}

        <DialogFooter>
          <Button
            variant="outline"
            onClick={() => {
              onOpenChange(false)
            }}
          >
            {t('common:actions.cancel')}
          </Button>
          <Button disabled={!canSubmit} onClick={submit}>
            {submitLabel}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
