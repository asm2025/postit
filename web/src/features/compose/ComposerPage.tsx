import { useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Link, useBlocker, useNavigate, useParams } from 'react-router'
import { ApiError, messageFor } from '@/api/errors'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { ErrorText } from '@/components/kit/ErrorText'
import { PageHeader } from '@/components/kit/PageHeader'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { AiPanel } from '@/features/ai/AiPanel'
import { useAiAvailable } from '@/features/ai/queries'
import { ErrorScreen, Loading } from '@/features/me/StatusScreens'
import { useAccess } from '@/workspace/useAccess'
import { PublishDialog } from '@/features/publish/PublishDialog'
import type { PublishJob } from '@/features/publish/queries'
import { overflowStart } from '@/components/kit/textMeasure'
import { usePreferences } from '@/features/me/usePreferences'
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
import { useDeletePost, usePost } from './queries'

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

function Composer() {
  const { t } = useTranslation(['compose', 'common', 'publish'])
  const navigate = useNavigate()
  const access = useAccess()
  const composer = useComposer()
  const { state, dirty, saving } = composer
  const canEdit = access.atLeast('edit')
  const aiAvailable = useAiAvailable()
  const canDelete = state.hasLiveHistory ? access.atLeast('publish') : canEdit
  const remove = useDeletePost()
  const [deleting, setDeleting] = useState(false)
  const deleted = useRef(false)
  const validation = useValidation()
  const [active, setActive] = useState<string | null>(null)
  const [publishing, setPublishing] = useState(false)
  const [notice, setNotice] = useState<PublishJob | null>(null)
  const { dateTime, date } = useFormat()
  const zone = usePreferences().data?.timezone
  const targetInfo = useTargetInfo()
  const canPublishHere = canEdit && state.targets.length > 0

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
  // save that has just finished is never mistaken for unsaved work.
  const blocker = useBlocker(
    ({ currentLocation, nextLocation }) =>
      currentLocation.pathname !== nextLocation.pathname &&
      !deleted.current &&
      !composer.creating() &&
      // A workspace switch clears this flag first: the page is going away on purpose, with its work kept or thrown away.
      hasUnsavedWork() &&
      isDirty(composer.current()),
  )

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={state.postId ? t('compose:page.titleEdit') : t('compose:page.titleNew')}>
        <div className="flex flex-wrap items-center gap-3">
          {state.status && <Badge variant="outline">{t(`compose:status.${state.status}`)}</Badge>}
          {canEdit ? (
            <>
              <Button disabled={saving || !dirty} onClick={() => void composer.save()}>
                {saving ? t('compose:page.saving') : t('compose:page.save')}
              </Button>
              {canPublishHere && (
                <Button
                  variant="outline"
                  disabled={saving}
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
            : notice.status === 'scheduled'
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

      <TargetPicker readOnly={!canEdit} />
      {canEdit && aiAvailable === true && <AiPanel onFix={onFix} />}
      <PostEditor readOnly={!canEdit} counters={<SharedCounters />} />
      <TargetTabs active={active} onActive={setActive} readOnly={!canEdit} />
      {canEdit && <ValidationSection validation={validation} onFix={onFix} />}

      {state.postId && publishing && (
        // Mounted per opening: a tick, a time, or a choice from the last one never carries over.
        <PublishDialog
          open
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
  const param = useParams().postId ?? 'new'
  const [session, setSession] = useState(() => ({ param, key: crypto.randomUUID() }))
  const [created, setCreated] = useState<string | null>(null)
  if (param !== session.param) {
    // Another post: a fresh draft. The post this draft just created keeps its provider.
    setSession({ param, key: param === created ? session.key : crypto.randomUUID() })
  }
  const id = param === 'new' ? null : param
  const post = usePost(id)

  if (id !== null && !post.data) {
    if (post.isError) {
      const missing = post.error instanceof ApiError && post.error.status === 404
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
        void navigate(`/compose/${newId}`, { replace: true })
      }}
    >
      <Composer />
    </ComposerProvider>
  )
}
