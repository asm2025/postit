import { useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Link, useBlocker, useLocation, useNavigate, useParams, useSearchParams } from 'react-router'
import { ApiError, messageFor } from '@/api/errors'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { ErrorText } from '@/components/kit/ErrorText'
import { PageHeader } from '@/components/kit/PageHeader'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { AiPanel } from '@/features/ai/AiPanel'
import { useAiAvailable, useAiProviders, type Generation } from '@/features/ai/queries'
import { RandomMode } from '@/features/ai/RandomMode'
import { wouldReplace } from '@/features/ai/generateRequest'
import { ErrorScreen, Loading } from '@/features/me/StatusScreens'
import { useAccess } from '@/workspace/useAccess'
import { PublishDialog } from '@/features/publish/PublishDialog'
import type { PublishJob } from '@/features/publish/queries'
import { overflowStart } from '@/components/kit/textMeasure'
import { useZone } from '@/features/me/timeZones'
import { useFormat } from '@/i18n/useFormat'
import { hasUnsavedWork } from '@/workspace/dirtyGuard'
import { ComposerProvider, useComposer } from './ComposerProvider'
import { isDirty } from './state'
import { applyFix } from './fixes'
import { PostEditor } from './PostEditor'
import { SharedCounters } from './SharedCounters'
import { TargetPicker } from './TargetPicker'
import { targetTextId } from './TargetTab'
import { TargetTabs } from './TargetTabs'
import { effectiveFor, useTargetInfo } from './useTargetInfo'
import { useValidation } from './useValidation'
import { ValidationSection } from './ValidationSection'
import type { Violation } from '@/components/kit/ViolationList'
import { UnsavedPanel } from './UnsavedPanel'
import { PostElsewhere } from './PostElsewhere'
import { useDeletePost, usePost, usePostElsewhere } from './queries'
import type { Account } from '@/features/accounts/queries'
import { AudiencePicker } from '@/features/email/AudiencePicker'
import { EmailEditor } from '@/features/email/EmailEditor'
import { usePlatforms } from '@/features/platforms/queries'

/** The save error that needs words and a way out of its own: the post is still being published. */
function SaveProblem({ error, postId }: { error: unknown; postId: string | null }) {
  const { t } = useTranslation('compose')
  if (error === null || error === undefined) return null
  if (error instanceof ApiError && error.code === 'post_locked') {
    return (
      <p role="alert" className="text-sm text-destructive">
        {t('locked.message')}{' '}
        {postId && (
          <Link to={`/queue?post=${postId}`} className="underline">
            {t('locked.queue')}
          </Link>
        )}
      </p>
    )
  }
  return <ErrorText error={messageFor(error)} />
}

/** A "publish now" job is due when it was made; the slack covers the server and database clocks differing a little. */
const DUE_NOW_SLACK_MS = 60_000

/**
 * Whether the job goes out later. The status alone cannot say: a platform that holds the post until its time takes
 * the upload at once, so such a job starts out `publishing`. Both times are the server's, never this device's.
 */
const isForLater = (job: PublishJob) =>
  job.status === 'scheduled' || Date.parse(job.scheduled_at) - Date.parse(job.created_at) > DUE_NOW_SLACK_MS

function Composer() {
  const { t } = useTranslation(['compose', 'common', 'publish'])
  const navigate = useNavigate()
  const access = useAccess()
  const composer = useComposer()
  const { state, dirty, saving, blockers } = composer
  const blocked = blockers.length > 0
  const canEdit = access.atLeast('edit')
  const aiAvailable = useAiAvailable()
  const aiOn = canEdit && aiAvailable === true
  const providers = useAiProviders(aiOn)
  const [params, setParams] = useSearchParams()
  // Random mode is the `?mode=ai` search parameter; where there is no AI to use, the parameter is ignored.
  const randomMode = aiOn && params.get('mode') === 'ai'
  const hasProvider = providers.isSuccess && providers.data.length > 0
  const [switching, setSwitching] = useState(false)
  const [fromRandom, setFromRandom] = useState<{ result: Generation; prompt: string } | null>(null)
  const setMode = (mode: 'write' | 'ai') => {
    const next = new URLSearchParams(params)
    if (mode === 'ai') {
      // The panel remounts on the way back: a result shown from an earlier random run is not news any more.
      setFromRandom(null)
      next.set('mode', 'ai')
    } else next.delete('mode')
    setParams(next, { replace: true })
  }
  const canDelete = state.hasLiveHistory ? access.atLeast('publish') : canEdit
  const remove = useDeletePost()
  const [deleting, setDeleting] = useState(false)
  const deleted = useRef(false)
  const validation = useValidation()
  const [active, setActive] = useState<string | null>(null)
  const [publishing, setPublishing] = useState(false)
  const [notice, setNotice] = useState<PublishJob | null>(null)
  const { dateTime, date } = useFormat()
  const zone = useZone()
  const targetInfo = useTargetInfo()
  const canPublishHere = canEdit && state.targets.length > 0
  const platforms = usePlatforms()

  // A direct target sends to an audience; an email agent (its `html_email` format) also gets the document editor.
  const directContent = (account: Account) => {
    const descriptor = platforms.data?.find((p) => p.platform === account.platform)
    const writesEmail = descriptor?.formats.some((f) => f.id === 'html_email') ?? false
    const found = validation.result?.targets.find((r) => r.account_id === account.id)?.violations ?? []
    return (
      <div className="flex flex-col gap-5">
        <AudiencePicker account={account} violations={found} />
        {writesEmail ? (
          <EmailEditor account={account} violations={found} />
        ) : (
          <p className="text-sm text-muted-foreground">{t('compose:email.notYet')}</p>
        )}
      </div>
    )
  }

  // A fix is either an action on the draft or a place for the cursor: the text it is about, with the overflow selected.
  const onFix = (target: string | null, violation: Violation) => {
    const fix = applyFix(composer.current(), target, violation)
    if (!fix) return
    if (!('focus' in fix)) {
      composer.dispatch(fix)
      return
    }
    if (fix.open) composer.dispatch(fix.open)
    if (fix.account) setActive(fix.account)
    window.setTimeout(() => {
      const el = document.getElementById(fix.account ? targetTextId(fix.account) : 'post-text')
      if (el instanceof HTMLTextAreaElement) {
        el.focus()
        // The limit is in the format's own measure (graphemes, bytes, weighted), so the overflow is found in it too,
        // over the link and tags as well when the platform counts them.
        const rules = targetInfo.find((i) =>
          fix.account ? i.account.id === fix.account : i.format?.text.max === fix.max,
        )?.format?.text
        const measure = rules?.measure ?? 'graphemes'
        const now = composer.current()
        const appended = rules?.includes_link_and_tags
          ? fix.account
            ? effectiveFor(now, fix.account)
            : now.base
          : undefined
        el.setSelectionRange(overflowStart(el.value, fix.max, measure, appended), el.value.length)
      }
    }, 0)
  }

  // Leaving the page with unsaved work asks first. `current()` is read when the navigation happens, so a
  // save that has just finished is never mistaken for unsaved work. An unfinished email block is unsaved work too.
  const blocker = useBlocker(
    ({ currentLocation, nextLocation }) =>
      currentLocation.pathname !== nextLocation.pathname &&
      !deleted.current &&
      !composer.creating() &&
      // A workspace switch clears this flag first: the page is going away on purpose, with its work kept or thrown away.
      hasUnsavedWork() &&
      (isDirty(composer.current()) || blocked),
  )

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={state.postId ? t('compose:page.titleEdit') : t('compose:page.titleNew')}>
        {canEdit && blocked && (
          <ul role="status" className="flex flex-col gap-1 text-sm text-amber-700 dark:text-amber-400">
            {blockers.map((b) => (
              <li key={b.key}>{b.reason}</li>
            ))}
          </ul>
        )}
        <div className="flex flex-wrap items-center gap-3">
          {state.status && <Badge variant="outline">{t(`compose:status.${state.status}`)}</Badge>}
          {canEdit ? (
            <>
              <Button disabled={saving || !dirty || blocked} onClick={() => void composer.save()}>
                {saving ? t('compose:page.saving') : t('compose:page.save')}
              </Button>
              {canPublishHere && (
                <Button
                  variant="outline"
                  disabled={saving || blocked}
                  onClick={() => {
                    void (async () => {
                      // The dialog publishes the saved post: anything unsaved is saved first, on the new ETag.
                      if (dirty || state.postId === null) {
                        // Typed during the save? Then what is saved is not what is on screen: stay and let it be saved.
                        if (!(await composer.save()) || isDirty(composer.current())) return
                      }
                      setPublishing(true)
                    })()
                  }}
                >
                  {dirty || state.postId === null ? t('publish:saveAndPublish') : t('publish:button')}
                </Button>
              )}
              {/* Random mode keeps its way back when the providers could not be read; with none, it has its own. */}
              {aiOn && (hasProvider || (randomMode && providers.isError)) && (
                <div role="group" aria-label={t('compose:mode.label')} className="flex gap-1">
                  <Button
                    variant={randomMode ? 'outline' : 'default'}
                    size="sm"
                    aria-pressed={!randomMode}
                    onClick={() => {
                      setMode('write')
                    }}
                  >
                    {t('compose:mode.manual')}
                  </Button>
                  <Button
                    variant={randomMode ? 'default' : 'outline'}
                    size="sm"
                    aria-pressed={randomMode}
                    onClick={() => {
                      // Any text AI would write over, saved or not, shared or one account's own: ask once, here.
                      const hasText = state.base.text.trim() !== '' || wouldReplace(state, state.targets)
                      if (!randomMode && hasText) setSwitching(true)
                      else setMode('ai')
                    }}
                  >
                    {t('compose:mode.ai')}
                  </Button>
                </div>
              )}
              <span role="status" className="text-sm text-muted-foreground">
                {dirty ? t('compose:page.unsaved') : state.postId ? t('compose:page.allSaved') : ''}
              </span>
            </>
          ) : (
            <p className="text-sm text-muted-foreground">{t('compose:page.readOnly')}</p>
          )}
          {state.postId && canDelete && (
            <Button
              variant="outline"
              className="ms-auto"
              onClick={() => {
                setDeleting(true)
              }}
            >
              {t('compose:page.delete')}
            </Button>
          )}
        </div>
      </PageHeader>

      {notice && (
        <p role="status" className="rounded-xl border border-line bg-raised px-4 py-2 text-sm">
          {notice.dry_run
            ? t('publish:outcome.dry')
            : isForLater(notice)
              ? t('publish:outcome.scheduled', {
                  time: zone
                    ? date(notice.scheduled_at, { dateStyle: 'medium', timeStyle: 'short', timeZone: zone })
                    : dateTime(notice.scheduled_at),
                })
              : t('publish:outcome.now')}{' '}
          <Link to={`/publish-jobs/${notice.id}`} className="underline">
            {t('publish:outcome.view')}
          </Link>
        </p>
      )}
      {composer.conflict && (
        <UnsavedPanel
          snapshot={composer.conflict}
          onReapply={composer.reapplyConflict}
          onDismiss={composer.clearConflict}
        />
      )}
      <SaveProblem error={composer.saveError} postId={state.postId} />

      {randomMode ? (
        <RandomMode
          onBack={() => {
            setMode('write')
          }}
          onDone={(result, prompt) => {
            setFromRandom({ result, prompt })
            setMode('write')
          }}
        />
      ) : (
        <>
          <TargetPicker readOnly={!canEdit} />
          {aiOn && (
            <AiPanel
              key={fromRandom?.result.generation_id ?? 'panel'}
              onFix={onFix}
              initialResult={fromRandom?.result}
              initialPrompt={fromRandom?.prompt}
              initiallyOpen={fromRandom !== null}
            />
          )}
          <PostEditor readOnly={!canEdit} counters={<SharedCounters />} />
          <TargetTabs active={active} onActive={setActive} readOnly={!canEdit} directContent={directContent} />
          {canEdit && <ValidationSection validation={validation} onFix={onFix} />}
        </>
      )}

      {state.postId && publishing && (
        // Mounted per opening: a tick, a time, or a choice from the last one never carries over.
        <PublishDialog
          open
          startAt={params.get('at')}
          onOpenChange={setPublishing}
          onPublished={(job) => {
            setNotice(job)
            // The post now says where this version went, and its status moved on.
            void composer.reload({ onlyIfClean: true }).catch(() => undefined)
          }}
        />
      )}
      <ConfirmDialog
        open={blocker.state === 'blocked'}
        title={t('compose:leave.title')}
        description={t('compose:leave.body')}
        confirmLabel={t('compose:leave.confirm')}
        destructive
        onCancel={() => {
          if (blocker.state === 'blocked') blocker.reset()
        }}
        onConfirm={() => {
          if (blocker.state === 'blocked') blocker.proceed()
        }}
      />
      <ConfirmDialog
        open={switching}
        title={t('compose:mode.switchTitle')}
        description={t('compose:mode.switchBody')}
        confirmLabel={t('compose:mode.switchConfirm')}
        onCancel={() => {
          setSwitching(false)
        }}
        onConfirm={() => {
          setSwitching(false)
          setMode('ai')
        }}
      />
      <ConfirmDialog
        open={deleting}
        title={t('compose:page.deleteTitle')}
        description={
          state.hasLiveHistory
            ? `${t('compose:page.deleteBody')} ${t('compose:page.deleteLive')}`
            : t('compose:page.deleteBody')
        }
        confirmLabel={t('compose:page.delete')}
        destructive
        busy={remove.isPending}
        onCancel={() => {
          setDeleting(false)
        }}
        onConfirm={() => {
          if (!state.postId) return
          remove.mutate(
            { id: state.postId, etag: state.etag },
            {
              onSuccess: () => {
                setDeleting(false)
                deleted.current = true // the post is gone: nothing left to lose by leaving
                void navigate('/compose')
              },
              onError: () => {
                setDeleting(false)
              },
            },
          )
        }}
      />
      <ErrorText error={remove.error ? messageFor(remove.error) : null} />
    </div>
  )
}

/**
 * `/compose/new` and `/compose/:postId`, one route so the provider survives the first save: the post's
 * URL changes, the draft (undo, the AI generation, any conflict panel) does not.
 */
export function ComposerRoute() {
  const { t } = useTranslation('compose')
  const navigate = useNavigate()
  // The first save moves to the post's own address; the mode (`?mode=ai`) goes with it.
  const { search } = useLocation()
  const param = useParams().postId ?? 'new'
  const [session, setSession] = useState(() => ({ param, key: crypto.randomUUID() }))
  const [created, setCreated] = useState<string | null>(null)
  if (param !== session.param) {
    // Another post: a fresh draft. The post this draft just created keeps its provider.
    setSession({ param, key: param === created ? session.key : crypto.randomUUID() })
  }
  const id = param === 'new' ? null : param
  const post = usePost(id)
  // Only a post never loaded is missing: a later refetch that fails keeps the copy on screen.
  const missing =
    id !== null && !post.data && post.isError && post.error instanceof ApiError && post.error.status === 404
  // A link opened in a new tab starts in the user's own workspace: look for the post in the others before
  // saying it is gone.
  const elsewhere = usePostElsewhere(id, missing)

  if (id !== null && !post.data) {
    if (post.isError) {
      if (missing && elsewhere.searching) return <Loading />
      if (missing && elsewhere.workspace) return <PostElsewhere workspace={elsewhere.workspace} />
      return (
        <ErrorScreen
          message={missing ? t('page.notFound') : messageFor(post.error)}
          onRetry={() => void post.refetch()}
        />
      )
    }
    return <Loading />
  }
  return (
    <ComposerProvider
      key={session.key}
      initial={post.data}
      onCreated={(newId) => {
        setCreated(newId)
        void navigate(`/compose/${newId}${search}`, { replace: true })
      }}
    >
      <Composer />
    </ComposerProvider>
  )
}
