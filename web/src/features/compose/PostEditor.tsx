import { ArrowDown, ArrowUp, X } from 'lucide-react'
import { useState, type ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { MediaThumb } from '@/components/kit/MediaThumb'
import { TagInput } from '@/components/kit/TagInput'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Switch } from '@/components/ui/switch'
import { Textarea } from '@/components/ui/textarea'
import { CampaignSelect } from '@/features/campaigns/CampaignSelect'
import { MediaPicker } from '@/features/media/MediaPicker'
import { useMediaItem } from '@/features/media/queries'
import { useComposer } from './ComposerProvider'

function MediaRow({
  id,
  alt,
  first,
  last,
  readOnly,
  onAlt,
  onMove,
  onRemove,
}: {
  id: string
  alt: string
  first: boolean
  last: boolean
  readOnly: boolean
  onAlt: (alt: string) => void
  onMove: (by: -1 | 1) => void
  onRemove: () => void
}) {
  const { t } = useTranslation('compose')
  const media = useMediaItem(id)
  const name = media.data?.original_filename ?? '…'
  return (
    <li className="flex items-start gap-3 rounded-xl border border-line p-2">
      {media.data ? <MediaThumb media={media.data} size="sm" /> : <div className="w-24" />}
      <div className="flex min-w-0 flex-1 flex-col gap-2">
        <Input
          dir="auto"
          disabled={readOnly}
          aria-label={t('editor.altText', { name })}
          placeholder={t('editor.altText', { name })}
          value={alt}
          onChange={(e) => {
            onAlt(e.target.value)
          }}
        />
        {!readOnly && (
          <div className="flex gap-1">
            <Button
              type="button"
              size="sm"
              variant="outline"
              disabled={first}
              aria-label={t('editor.moveUp', { name })}
              onClick={() => {
                onMove(-1)
              }}
            >
              <ArrowUp aria-hidden="true" className="size-4" />
            </Button>
            <Button
              type="button"
              size="sm"
              variant="outline"
              disabled={last}
              aria-label={t('editor.moveDown', { name })}
              onClick={() => {
                onMove(1)
              }}
            >
              <ArrowDown aria-hidden="true" className="size-4" />
            </Button>
            <Button
              type="button"
              size="sm"
              variant="outline"
              aria-label={t('editor.remove', { name })}
              onClick={onRemove}
            >
              <X aria-hidden="true" className="size-4" />
            </Button>
          </div>
        )}
      </div>
    </li>
  )
}

/**
 * The shared post: text, link, tags, files, the AI disclosure, and the campaign. Everything a person types keeps
 * its own direction. `counters` is where the live text limits go (one per distinct target limit).
 */
export function PostEditor({ readOnly, counters }: { readOnly: boolean; counters?: ReactNode }) {
  const { t } = useTranslation('compose')
  const { state, dispatch } = useComposer()
  const { base } = state
  const [picking, setPicking] = useState(false)

  const setMedia = (media: typeof base.media) => {
    dispatch({ type: 'setBase', patch: { media } })
  }
  const move = (index: number, by: -1 | 1) => {
    const next = [...base.media]
    const [item] = next.splice(index, 1)
    next.splice(index + by, 0, item)
    setMedia(next)
  }

  return (
    <div className="flex flex-col gap-5">
      <div className="flex flex-col gap-1.5">
        <Label htmlFor="post-text">{t('editor.text')}</Label>
        <Textarea
          id="post-text"
          dir="auto"
          rows={6}
          readOnly={readOnly}
          value={base.text}
          onChange={(e) => {
            dispatch({ type: 'setBase', patch: { text: e.target.value } })
          }}
        />
        {counters && <div className="flex flex-wrap gap-x-4 gap-y-1">{counters}</div>}
      </div>
      <div className="flex flex-col gap-1.5">
        <Label htmlFor="post-link">{t('editor.link')}</Label>
        <Input
          id="post-link"
          type="url"
          dir="auto"
          readOnly={readOnly}
          value={base.link ?? ''}
          onChange={(e) => {
            dispatch({ type: 'setBase', patch: { link: e.target.value === '' ? null : e.target.value } })
          }}
        />
      </div>
      <div className="flex flex-col gap-1.5">
        <Label>{t('editor.tags')}</Label>
        <TagInput
          hashtags
          label={t('editor.tags')}
          disabled={readOnly}
          value={base.tags}
          onChange={(tags) => {
            dispatch({ type: 'setBase', patch: { tags } })
          }}
        />
      </div>
      <div className="flex flex-col gap-2">
        <Label>{t('editor.media')}</Label>
        {base.media.length === 0 ? (
          <p className="text-sm text-muted-foreground">{t('editor.noMedia')}</p>
        ) : (
          <ul className="flex flex-col gap-2">
            {base.media.map((item, i) => (
              <MediaRow
                key={item.media_id}
                id={item.media_id}
                alt={item.alt_text ?? ''}
                first={i === 0}
                last={i === base.media.length - 1}
                readOnly={readOnly}
                onAlt={(alt) => {
                  setMedia(base.media.map((m, j) => (j === i ? { ...m, alt_text: alt === '' ? null : alt } : m)))
                }}
                onMove={(by) => {
                  move(i, by)
                }}
                onRemove={() => {
                  setMedia(base.media.filter((_, j) => j !== i))
                }}
              />
            ))}
          </ul>
        )}
        {!readOnly && (
          <Button
            type="button"
            variant="outline"
            className="w-fit"
            onClick={() => {
              setPicking(true)
            }}
          >
            {t('editor.addMedia')}
          </Button>
        )}
        {picking && (
          <MediaPicker
            open
            onOpenChange={setPicking}
            selected={base.media.map((m) => m.media_id)}
            onConfirm={(ids) => {
              // Keep the description of a file that stays; a new file starts without one.
              const known = new Map(base.media.map((m) => [m.media_id, m.alt_text]))
              setMedia(ids.map((id) => ({ media_id: id, alt_text: known.get(id) ?? null })))
            }}
          />
        )}
      </div>
      <label className="flex items-center gap-2 text-sm">
        <Switch
          disabled={readOnly}
          checked={base.disclose_ai_generated}
          onCheckedChange={(on) => {
            dispatch({ type: 'setBase', patch: { disclose_ai_generated: on } })
          }}
        />
        {t('editor.disclose')}
      </label>
      <div className="flex max-w-xs flex-col gap-1.5">
        <Label>{t('editor.campaign')}</Label>
        <CampaignSelect
          aria-label={t('editor.campaign')}
          disabled={readOnly}
          value={base.campaign_id}
          onChange={(campaign_id) => {
            dispatch({ type: 'setBase', patch: { campaign_id } })
          }}
        />
      </div>
    </div>
  )
}
