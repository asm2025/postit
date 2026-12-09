import { useEffect, useId, useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { ViolationList, type Violation } from '@/components/kit/ViolationList'
import { Button } from '@/components/ui/button'
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuGroup,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from '@/components/ui/dropdown-menu'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import type { Account } from '@/features/accounts/queries'
import { useBrandProfile } from '@/features/brand/queries'
import { useComposer, type KeptDrafts } from '@/features/compose/ComposerProvider'
import type { ComposerState, TargetOverride } from '@/features/compose/state'
import { useAccess } from '@/workspace/useAccess'
import { BlockEditor } from './BlockEditor'
import { EmailPreview } from './EmailPreview'
import { TestSendButton } from './TestSendButton'
import {
  defaultEmailLanguage,
  EMAIL_LANGUAGE_DIR,
  EMAIL_LANGUAGES,
  emailPreviewId,
  emptyDocument,
  isComplete,
  moveBlock,
  newBlock,
  sameBlocks,
  storedBlocks,
  type DraftBlock,
  type EmailBlock,
  type EmailDocument,
  type EmailLanguage,
} from './blocks'

const EMPTY: TargetOverride = { patch: {}, options: {} }

/** A draft block and the key it keeps on screen while it moves. */
interface Item {
  key: number
  block: DraftBlock
  /**
   * The block as the post stores it, while it is not changed here: it stays in the post as it is, even one this
   * editor calls unfinished (another client may save an image without alt text, which the server accepts).
   */
  stored: EmailBlock | null
}

let nextKey = 0
const itemOf = (block: DraftBlock): Item => ({ key: ++nextKey, block, stored: null })
const itemsOf = (blocks: readonly EmailBlock[]) => blocks.map((block) => ({ ...itemOf(block), stored: block }))

/** Whether the post holds the item: a finished block, or a stored one nobody has changed here. */
const inPost = (item: Item) => item.stored !== null || isComplete(item.block)

/** The blocks the post stores for `items`: untouched stored ones as they are, finished ones in their wire form. */
function postBlocks(items: readonly Item[]): EmailBlock[] {
  return items.flatMap((item) => (item.stored ? [item.stored] : storedBlocks([item.block])))
}

/** The item a stored block's index points at (a violation's `email.blocks[i]`), or null past the last one. */
function itemIndexOfStored(items: readonly Item[], stored: number): number | null {
  let seen = -1
  for (const [i, item] of items.entries()) {
    if (inPost(item)) seen += 1
    if (seen === stored) return i
  }
  return null
}

/** The block types "Add block" offers first; raw HTML sits apart, under "Advanced". */
const BASIC: EmailBlock['type'][] = ['heading', 'text', 'image', 'button', 'divider']

/** The blocks an account's email stores, or those a new email starts with. */
function storedBlocksOf(state: ComposerState, account: string): EmailBlock[] {
  const email = account in state.overrides ? state.overrides[account].patch.email : null
  return email?.blocks ?? emptyDocument('en-US').blocks
}

/**
 * What the composer keeps of `items` while the editor is not shown: blocks being written that are not finished, or
 * nothing. They fit the post while it stores what the editor would.
 */
function keptOf(items: Item[], account: string): KeptDrafts | null {
  const projection = postBlocks(items)
  return items.some((i) => !inPost(i))
    ? { value: items, account, fits: (s) => sameBlocks(projection, storedBlocksOf(s, account)) }
    : null
}

/** The stored block a violation's path names (`email.blocks[2].alt` is 2), or null for any other path. */
function storedIndexOf(path: string | null | undefined): number | null {
  const m = /^email\.blocks\[(\d+)\]/.exec(path ?? '')
  return m ? Number(m[1]) : null
}

/**
 * An email target's document: subject, preview text, language, and the body's blocks. The blocks live here as drafts,
 * so an image not picked yet or a button whose link is half typed can sit in place; only finished blocks, and stored
 * blocks nobody has changed here, are written to the target's override, and while a block being written is
 * unfinished the composer cannot save or publish.
 */
export function EmailEditor({ account, violations = [] }: { account: Account; violations?: readonly Violation[] }) {
  const { t } = useTranslation('email')
  const id = useId()
  const { state, current, dispatch, setBlocker, draftsFor, keepDrafts } = useComposer()
  const readOnly = !useAccess().atLeast('edit')
  const brand = useBrandProfile()
  const fallback = emptyDocument(defaultEmailLanguage(brand.data))
  const stored = account.id in state.overrides ? (state.overrides[account.id].patch.email ?? null) : null
  const doc = stored ?? fallback

  const blockerKey = `email:${account.id}`
  // Unfinished blocks kept from the last time this editor was shown (another tab, the other layout), if they still
  // sit around the blocks the post stores.
  const [items, setItems] = useState<Item[]>(() => {
    const kept = draftsFor(blockerKey) as Item[] | undefined
    return kept && sameBlocks(postBlocks(kept), doc.blocks) ? kept : itemsOf(doc.blocks)
  })
  // The stored blocks last seen: when they change from outside (a reload, an undo), the drafts follow them.
  const [seen, setSeen] = useState<EmailBlock[]>(() => doc.blocks)
  if (!sameBlocks(seen, doc.blocks)) {
    setSeen(doc.blocks)
    if (!sameBlocks(postBlocks(items), doc.blocks)) setItems(itemsOf(doc.blocks))
  }

  /** Writes the whole document: a new email is not a change until this first runs. */
  const write = (next: Item[], fields: Partial<Omit<EmailDocument, 'blocks'>> = {}) => {
    const now = current().overrides[account.id] ?? EMPTY
    const base = now.patch.email ?? fallback
    const blocks = postBlocks(next)
    setItems(next)
    setSeen(blocks)
    // The composer asks whether kept work fits after every change: it must already know this one's blocks.
    keepDrafts(blockerKey, keptOf(next, account.id))
    dispatch({
      type: 'setOverride',
      account: account.id,
      override: { patch: { ...now.patch, email: { ...base, ...fields, blocks } }, options: now.options },
    })
  }

  // Blocks being written and not finished: held back from the post, and holding back save and publish.
  const unfinished = items.filter((item) => !inPost(item)).length
  const reason = unfinished > 0 ? t('editor.blocked', { count: unfinished, name: account.display_name }) : null
  // Unfinished work stays above the tabs, and keeps holding back save and publish while this editor is not shown; the
  // composer drops both when the account leaves the post or a reload stores other blocks.
  useEffect(() => {
    keepDrafts(blockerKey, keptOf(items, account.id))
    setBlocker(blockerKey, reason, account.id)
  }, [keepDrafts, setBlocker, blockerKey, items, unfinished, reason, account.id])

  const byDraft = new Map<number, Violation[]>()
  for (const v of violations) {
    const index = storedIndexOf(v.path)
    const draft = index === null ? null : itemIndexOfStored(items, index)
    if (draft !== null) byDraft.set(draft, [...(byDraft.get(draft) ?? []), v])
  }
  const subjectProblems = violations.filter((v) => v.path?.startsWith('email.subject'))
  const dir = EMAIL_LANGUAGE_DIR[doc.language]
  const content = useMemo(() => ({ lang: doc.language, dir }), [doc.language, dir])
  // What the preview and a test send show: what the post holds, without the blocks still being written.
  const sendable = useMemo<EmailDocument>(() => ({ ...doc, blocks: postBlocks(items) }), [doc, items])
  const options = account.id in state.overrides ? state.overrides[account.id].options : EMPTY.options

  return (
    <section aria-label={t('editor.title')} className="grid gap-6 xl:grid-cols-2">
      <div className="flex min-w-0 flex-col gap-4">
        <div className="flex flex-col gap-1.5">
          <Label htmlFor={`${id}-subject`}>
            {t('editor.subject')}
            <span aria-hidden="true" className="ms-0.5 text-destructive">
              *
            </span>
          </Label>
          <Input
            id={`${id}-subject`}
            dir="auto"
            required
            readOnly={readOnly}
            aria-invalid={subjectProblems.length > 0 || undefined}
            value={doc.subject}
            onChange={(e) => {
              write(items, { subject: e.target.value })
            }}
          />
          {subjectProblems.length > 0 && <ViolationList violations={subjectProblems} accounts={[]} />}
        </div>
        <div className="flex flex-col gap-1.5">
          <Label htmlFor={`${id}-preheader`}>{t('editor.preheader')}</Label>
          <Input
            id={`${id}-preheader`}
            dir="auto"
            readOnly={readOnly}
            aria-describedby={`${id}-preheader-help`}
            value={doc.preheader ?? ''}
            onChange={(e) => {
              write(items, { preheader: e.target.value === '' ? null : e.target.value })
            }}
          />
          <p id={`${id}-preheader-help`} className="text-xs text-muted-foreground">
            {t('editor.preheaderHelp')}
          </p>
        </div>
        {EMAIL_LANGUAGES.length > 1 && (
          <div className="flex flex-col gap-1.5">
            <Label>{t('editor.language')}</Label>
            <OptionSelect
              aria-label={t('editor.language')}
              disabled={readOnly}
              value={doc.language}
              options={EMAIL_LANGUAGES.map((l) => ({ value: l, label: t(`languages.${l}`) }))}
              onChange={(language) => {
                write(items, { language: language as EmailLanguage })
              }}
            />
          </div>
        )}
        {/* The blocks' words are the email's, not the app's: each field runs in the document's own language and
            direction, while the controls around them follow the app. */}
        <ol aria-label={t('editor.blocks')} className="flex flex-col gap-3">
          {items.map(({ key, block, stored }, i) => (
            <BlockEditor
              key={key}
              block={block}
              stored={stored !== null}
              n={i + 1}
              first={i === 0}
              last={i === items.length - 1}
              readOnly={readOnly}
              violations={byDraft.get(i)}
              previewId={readOnly ? undefined : emailPreviewId(account.id)}
              content={content}
              onChange={(next) => {
                write(items.map((item, j) => (j === i ? { key, block: next, stored: null } : item)))
              }}
              onMove={(by) => {
                write(moveBlock(items, i, i + by))
              }}
              onRemove={() => {
                write(items.filter((_, j) => j !== i))
              }}
            />
          ))}
        </ol>
        {!readOnly && (
          <div>
            <DropdownMenu>
              <DropdownMenuTrigger asChild>
                <Button type="button" variant="outline">
                  {t('editor.add')}
                </Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent align="start">
                {BASIC.map((type) => (
                  <DropdownMenuItem
                    key={type}
                    onSelect={() => {
                      write([...items, itemOf(newBlock(type))])
                    }}
                  >
                    {t(`types.${type}`)}
                  </DropdownMenuItem>
                ))}
                <DropdownMenuSeparator />
                <DropdownMenuGroup>
                  <DropdownMenuLabel>{t('editor.advanced')}</DropdownMenuLabel>
                  <DropdownMenuItem
                    onSelect={() => {
                      write([...items, itemOf(newBlock('html'))])
                    }}
                  >
                    {t('types.html')}
                  </DropdownMenuItem>
                </DropdownMenuGroup>
              </DropdownMenuContent>
            </DropdownMenu>
          </div>
        )}
      </div>
      {!readOnly && (
        // Sticky beside the blocks, but never taller than the window: the column scrolls on its own.
        <div className="flex min-w-0 flex-col gap-4 xl:sticky xl:top-4 xl:max-h-[calc(100dvh-2rem)] xl:self-start xl:overflow-y-auto">
          <EmailPreview account={account.id} doc={sendable} options={options} leftOut={unfinished} />
          <TestSendButton account={account.id} doc={sendable} />
        </div>
      )}
    </section>
  )
}
