import { useEffect, useId, useRef, useState, type ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { MediaThumb } from '@/components/kit/MediaThumb'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { TextCounter } from '@/components/kit/TextCounter'
import { ViolationList, type Violation } from '@/components/kit/ViolationList'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Textarea } from '@/components/ui/textarea'
import { MediaPicker } from '@/features/media/MediaPicker'
import { useMediaItem } from '@/features/media/queries'
import { cn } from '@/lib/utils'
import { HTML_BLOCK_MAX_BYTES, imageLink, insertMergeTag, isComplete, isSendableLink, type DraftBlock } from './blocks'
import { MergeFieldMenu } from './MergeFieldMenu'

const encoder = new TextEncoder()

interface Props {
  block: DraftBlock
  onChange: (block: DraftBlock) => void
  /** Moves the block one place up (`-1`) or down (`1`). */
  onMove: (by: -1 | 1) => void
  onRemove: () => void
  first: boolean
  last: boolean
  /** Its place on screen, counting from 1. */
  n: number
  readOnly: boolean
  /** What the server's check found in this block. */
  violations?: readonly Violation[]
  /** The id of the preview, which the raw HTML block links to. */
  previewId?: string
  /**
   * The email's language and direction, set on the fields that hold the email's own words. The block's controls
   * (move, remove, hints) are the app's and follow its direction.
   */
  content: Content
  /** The block as the post stores it, not changed here: unfinished, it is marked but stays in the post. */
  stored?: boolean
}

interface Content {
  lang: string
  dir: 'ltr' | 'rtl'
}

/** A hint under a field, announced with it. */
function Hint({ id, children, problem }: { id: string; children: ReactNode; problem?: boolean }) {
  return (
    <p id={id} className={cn('text-xs', problem ? 'text-destructive' : 'text-muted-foreground')}>
      {children}
    </p>
  )
}

/** The image a block holds, or why it cannot be shown. */
function ChosenImage({ asset }: { asset: string }) {
  const { t } = useTranslation('email')
  const media = useMediaItem(asset)
  if (media.data) return <MediaThumb media={media.data} size="sm" />
  if (media.isError) return <p className="text-xs text-destructive">{t('image.gone')}</p>
  return null
}

function ImageFields({
  block,
  onChange,
  readOnly,
  content,
}: {
  block: Extract<DraftBlock, { type: 'image' }>
  onChange: (block: DraftBlock) => void
  readOnly: boolean
  content: Content
}) {
  const { t } = useTranslation('email')
  const id = useId()
  const [picking, setPicking] = useState(false)
  const link = imageLink(block)
  const linkBad = link.trim() !== '' && !isSendableLink(link)
  const set = (patch: Partial<{ asset: string | null; alt: string; link: string }>) => {
    onChange({ ...block, ...patch } as DraftBlock)
  }
  return (
    <div className="flex flex-col gap-3">
      <div className="flex flex-wrap items-end gap-3">
        {block.asset !== null && <ChosenImage asset={block.asset} />}
        {!readOnly && (
          <Button
            type="button"
            variant="outline"
            onClick={() => {
              setPicking(true)
            }}
          >
            {block.asset === null ? t('image.pick') : t('image.change')}
          </Button>
        )}
      </div>
      <div className="flex flex-col gap-1.5">
        <Label htmlFor={`${id}-alt`}>
          {t('image.alt')}
          <span aria-hidden="true" className="ms-0.5 text-destructive">
            *
          </span>
        </Label>
        <Input
          id={`${id}-alt`}
          {...content}
          required
          readOnly={readOnly}
          aria-describedby={block.alt.trim() === '' ? `${id}-alt-hint` : undefined}
          value={block.alt}
          onChange={(e) => {
            set({ alt: e.target.value })
          }}
        />
        {block.alt.trim() === '' && <Hint id={`${id}-alt-hint`}>{t('image.altMissing')}</Hint>}
      </div>
      <div className="flex flex-col gap-1.5">
        <Label htmlFor={`${id}-link`}>{t('image.link')}</Label>
        <Input
          id={`${id}-link`}
          type="url"
          dir="ltr"
          readOnly={readOnly}
          aria-invalid={linkBad || undefined}
          aria-describedby={linkBad ? `${id}-link-hint` : undefined}
          value={link}
          onChange={(e) => {
            set({ link: e.target.value })
          }}
        />
        {linkBad && (
          <Hint id={`${id}-link-hint`} problem>
            {t('image.linkInvalid')}
          </Hint>
        )}
      </div>
      {picking && (
        <MediaPicker
          open
          onOpenChange={setPicking}
          kinds={['image']}
          selected={block.asset === null ? [] : [block.asset]}
          onConfirm={(ids) => {
            // One image per block: the last one picked.
            set({ asset: ids.at(-1) ?? null })
          }}
        />
      )}
    </div>
  )
}

/** One block of an email: its own fields, its place among the others, and whether it can be stored yet. */
export function BlockEditor({
  block,
  onChange,
  onMove,
  onRemove,
  first,
  last,
  n,
  readOnly,
  violations = [],
  previewId,
  content,
  stored = false,
}: Props) {
  const { t } = useTranslation('email')
  const id = useId()
  const text = useRef<HTMLTextAreaElement>(null)
  const up = useRef<HTMLButtonElement>(null)
  const down = useRef<HTMLButtonElement>(null)
  // The way this block was just moved, until the render that shows it in its new place.
  const moved = useRef<-1 | 1 | null>(null)
  useEffect(() => {
    const by = moved.current
    moved.current = null
    // A move to the top or the bottom disables the button that did it: focus goes to the one still working.
    if (by === -1 && first) down.current?.focus()
    else if (by === 1 && last) up.current?.focus()
  })
  const move = (by: -1 | 1) => {
    moved.current = by
    onMove(by)
  }
  const unfinished = !isComplete(block)
  const invalid = violations.length > 0

  let fields: ReactNode
  switch (block.type) {
    case 'heading':
      fields = (
        <div className="flex flex-wrap items-end gap-3">
          <div className="flex min-w-0 flex-1 flex-col gap-1.5">
            <Label htmlFor={`${id}-heading`}>{t('heading.text')}</Label>
            <Input
              id={`${id}-heading`}
              {...content}
              readOnly={readOnly}
              value={block.text}
              onChange={(e) => {
                onChange({ ...block, text: e.target.value })
              }}
            />
          </div>
          <OptionSelect
            aria-label={t('heading.level')}
            disabled={readOnly}
            value={block.level}
            options={[
              { value: 'h1', label: t('heading.h1') },
              { value: 'h2', label: t('heading.h2') },
            ]}
            onChange={(level) => {
              onChange({ ...block, level: level as typeof block.level })
            }}
          />
        </div>
      )
      break
    case 'text':
      fields = (
        <div className="flex flex-col gap-1.5">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <Label htmlFor={`${id}-text`}>{t('text.text')}</Label>
            {!readOnly && (
              <MergeFieldMenu
                onInsert={(field, fallback) => {
                  const cursor = text.current?.selectionStart ?? block.text.length
                  const next = insertMergeTag(block.text, cursor, field, fallback)
                  onChange({ ...block, text: next.text })
                  window.setTimeout(() => {
                    text.current?.focus()
                    text.current?.setSelectionRange(next.cursor, next.cursor)
                  }, 0)
                }}
              />
            )}
          </div>
          <Textarea
            ref={text}
            id={`${id}-text`}
            {...content}
            rows={4}
            readOnly={readOnly}
            value={block.text}
            onChange={(e) => {
              onChange({ ...block, text: e.target.value })
            }}
          />
        </div>
      )
      break
    case 'image':
      fields = <ImageFields block={block} onChange={onChange} readOnly={readOnly} content={content} />
      break
    case 'button': {
      const urlBad = !isSendableLink(block.url)
      fields = (
        <div className="flex flex-col gap-3">
          <div className="flex flex-col gap-1.5">
            <Label htmlFor={`${id}-label`}>{t('button.label')}</Label>
            <Input
              id={`${id}-label`}
              {...content}
              required
              readOnly={readOnly}
              aria-describedby={block.label.trim() === '' ? `${id}-label-hint` : undefined}
              value={block.label}
              onChange={(e) => {
                onChange({ ...block, label: e.target.value })
              }}
            />
            {block.label.trim() === '' && <Hint id={`${id}-label-hint`}>{t('button.labelMissing')}</Hint>}
          </div>
          <div className="flex flex-col gap-1.5">
            <Label htmlFor={`${id}-url`}>{t('button.url')}</Label>
            <Input
              id={`${id}-url`}
              type="url"
              dir="ltr"
              required
              readOnly={readOnly}
              placeholder="https://"
              aria-invalid={(urlBad && block.url !== '') || undefined}
              aria-describedby={urlBad ? `${id}-url-hint` : undefined}
              value={block.url}
              onChange={(e) => {
                onChange({ ...block, url: e.target.value })
              }}
            />
            {urlBad && (
              <Hint id={`${id}-url-hint`} problem={block.url !== ''}>
                {t('button.urlInvalid')}
              </Hint>
            )}
          </div>
        </div>
      )
      break
    }
    case 'divider':
      fields = (
        <div className="flex flex-col gap-2">
          <hr className="border-line" />
          <p className="text-xs text-muted-foreground">{t('divider.hint')}</p>
        </div>
      )
      break
    case 'html': {
      const bytes = encoder.encode(block.html).length
      fields = (
        <div className="flex flex-col gap-1.5">
          <Label htmlFor={`${id}-html`}>{t('html.label')}</Label>
          <p id={`${id}-html-warning`} className="text-xs text-muted-foreground">
            {t('html.warning')}{' '}
            {previewId && (
              <a href={`#${previewId}`} className="underline">
                {t('html.preview')}
              </a>
            )}
          </p>
          <Textarea
            id={`${id}-html`}
            dir="ltr"
            rows={8}
            spellCheck={false}
            className="font-mono text-xs"
            readOnly={readOnly}
            aria-describedby={`${id}-html-warning`}
            value={block.html}
            onChange={(e) => {
              onChange({ ...block, html: e.target.value })
            }}
          />
          <p className="flex items-center gap-1.5 text-xs text-muted-foreground">
            {t('html.size')} <TextCounter count={bytes} max={HTML_BLOCK_MAX_BYTES} />
          </p>
        </div>
      )
      break
    }
  }

  const type = t(`types.${block.type}`)
  return (
    <li
      aria-label={t('block.label', { n, type })}
      data-unfinished={unfinished || undefined}
      data-invalid={invalid || undefined}
      className={cn(
        'flex flex-col gap-3 rounded-xl border bg-background p-4',
        unfinished ? 'border-dashed border-amber-500' : invalid ? 'border-destructive' : 'border-line',
      )}
    >
      <div className="flex flex-wrap items-center gap-2">
        <h4 className="text-sm font-semibold">{type}</h4>
        {!readOnly && (
          <div className="ms-auto flex gap-1">
            <Button
              ref={up}
              type="button"
              variant="ghost"
              size="sm"
              disabled={first}
              onClick={() => {
                move(-1)
              }}
            >
              {t('block.moveUp')}
            </Button>
            <Button
              ref={down}
              type="button"
              variant="ghost"
              size="sm"
              disabled={last}
              onClick={() => {
                move(1)
              }}
            >
              {t('block.moveDown')}
            </Button>
            <Button type="button" variant="ghost" size="sm" onClick={onRemove}>
              {t('block.remove')}
            </Button>
          </div>
        )}
      </div>
      {unfinished && (
        <p className="text-sm font-medium text-amber-700 dark:text-amber-400">
          {stored ? t('block.storedUnfinished') : t('block.unfinished')}
        </p>
      )}
      {fields}
      {invalid && <ViolationList violations={violations} accounts={[]} />}
    </li>
  )
}
