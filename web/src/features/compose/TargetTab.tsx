import type { ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { PlatformBadge } from '@/components/kit/PlatformBadge'
import { TagInput } from '@/components/kit/TagInput'
import { TextCounter } from '@/components/kit/TextCounter'
import { parseSchema } from '@/components/kit/schema'
import { Checkbox } from '@/components/ui/checkbox'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group'
import { Textarea } from '@/components/ui/textarea'
import type { Account } from '@/features/accounts/queries'
import { useMediaItems } from '@/features/media/queries'
import { useComposer } from './ComposerProvider'
import { OptionsForm } from './OptionsForm'
import { usePublishOptions } from './queries'
import type { TargetOverride } from './state'
import type { TargetInfo } from './useTargetInfo'

/** The id of an account's own text field, so a fix can put the cursor there. */
export const targetTextId = (account: string) => `target-text-${account}`

const EMPTY: TargetOverride = { patch: {}, options: {} }

/** The heading of a target: its platform and account name. */
export function TargetHeading({ info }: { info: TargetInfo }) {
  return (
    <span className="flex items-center gap-2">
      {info.descriptor && <PlatformBadge platform={info.descriptor} size="sm" showName={false} />}
      <bdi dir="auto">{info.account.display_name}</bdi>
    </span>
  )
}

/**
 * One target: the shared post as it is, or its own text, link, tags, and files; and the options its agent takes. A
 * direct (email) target shows `directContent` instead of the post fields, which the email editor fills.
 */
export function TargetTab({
  info,
  readOnly,
  directContent,
}: {
  info: TargetInfo
  readOnly: boolean
  directContent?: (account: Account) => ReactNode
}) {
  const { t } = useTranslation('compose')
  const { state, dispatch } = useComposer()
  const id = info.account.id
  const own = id in state.overrides ? state.overrides[id] : EMPTY
  const hasOwn = Object.keys(own.patch).some((k) => own.patch[k as keyof typeof own.patch] !== undefined)
  const optionsSchema = usePublishOptions(id)
  const fields = optionsSchema.data ? parseSchema(optionsSchema.data) : []
  const postMedia = useMediaItems(state.base.media.map((m) => m.media_id))

  const set = (next: TargetOverride) => {
    const empty = Object.keys(next.patch).length === 0 && Object.keys(next.options).length === 0
    dispatch({ type: 'setOverride', account: id, override: empty ? null : next })
  }
  const setPatch = (patch: TargetOverride['patch']) => {
    set({ ...own, patch })
  }
  const chooseOwn = (mode: string) => {
    if (mode === 'own') {
      const { text, tags, link } = state.base
      setPatch({ text, tags: [...tags], link })
    } else {
      set({ patch: {}, options: own.options })
    }
  }

  const mediaIds = own.patch.media ?? state.base.media.map((m) => m.media_id)
  const toggleMedia = (mediaId: string, on: boolean) => {
    const wanted = new Set(on ? [...mediaIds, mediaId] : mediaIds.filter((m) => m !== mediaId))
    const subset = state.base.media.map((m) => m.media_id).filter((m) => wanted.has(m))
    // Every file again means "the post's files": the key goes, so later changes to the post still reach this account.
    const rest = { ...own.patch }
    delete rest.media
    setPatch(subset.length === state.base.media.length ? rest : { ...rest, media: subset })
  }

  return (
    <div className="flex flex-col gap-5">
      {info.descriptor?.kind === 'direct' ? (
        (directContent?.(info.account) ?? <p className="text-sm text-muted-foreground">{t('email.notYet')}</p>)
      ) : (
        <>
          <RadioGroup
            aria-label={t('target.mode', { name: info.account.display_name })}
            value={hasOwn ? 'own' : 'shared'}
            disabled={readOnly}
            onValueChange={chooseOwn}
          >
            <label className="flex items-center gap-2 text-sm">
              <RadioGroupItem value="shared" />
              {t('target.shared')}
            </label>
            <label className="flex items-center gap-2 text-sm">
              <RadioGroupItem value="own" />
              {t('target.own')}
            </label>
          </RadioGroup>
          {hasOwn && (
            <div className="flex flex-col gap-4">
              <div className="flex flex-col gap-1.5">
                <Label htmlFor={targetTextId(id)}>{t('editor.text')}</Label>
                <Textarea
                  id={targetTextId(id)}
                  dir="auto"
                  rows={5}
                  readOnly={readOnly}
                  value={own.patch.text ?? state.base.text}
                  onChange={(e) => {
                    setPatch({ ...own.patch, text: e.target.value })
                  }}
                />
                {info.count && <TextCounter count={info.count.used} max={info.count.max} />}
              </div>
              <div className="flex flex-col gap-1.5">
                <Label htmlFor={`target-link-${id}`}>{t('editor.link')}</Label>
                <Input
                  id={`target-link-${id}`}
                  type="url"
                  dir="auto"
                  readOnly={readOnly}
                  value={own.patch.link === undefined ? (state.base.link ?? '') : (own.patch.link ?? '')}
                  onChange={(e) => {
                    setPatch({ ...own.patch, link: e.target.value === '' ? null : e.target.value })
                  }}
                />
              </div>
              <div className="flex flex-col gap-1.5">
                <Label>{t('editor.tags')}</Label>
                <TagInput
                  hashtags
                  label={t('editor.tags')}
                  disabled={readOnly}
                  value={own.patch.tags ?? state.base.tags}
                  onChange={(tags) => {
                    setPatch({ ...own.patch, tags })
                  }}
                />
              </div>
              {state.base.media.length > 0 && (
                <fieldset className="flex flex-col gap-1.5">
                  <legend className="text-sm font-medium">{t('target.files')}</legend>
                  {state.base.media.map((m) => {
                    const name = postMedia.find((x) => x.id === m.media_id)?.original_filename ?? m.media_id
                    return (
                      <label key={m.media_id} className="flex items-center gap-2 text-sm">
                        <Checkbox
                          disabled={readOnly}
                          checked={mediaIds.includes(m.media_id)}
                          onCheckedChange={(on) => {
                            toggleMedia(m.media_id, on === true)
                          }}
                        />
                        <bdi dir="auto">{name}</bdi>
                      </label>
                    )
                  })}
                </fieldset>
              )}
            </div>
          )}
        </>
      )}
      {fields.length > 0 && (
        <section className="flex flex-col gap-3" aria-label={t('target.options', { name: info.account.display_name })}>
          <h3 className="text-sm font-semibold">{t('target.optionsTitle')}</h3>
          <OptionsForm
            fields={fields}
            options={own.options}
            disabled={readOnly}
            onChange={(options) => {
              set({ ...own, options })
            }}
          />
        </section>
      )}
    </div>
  )
}
