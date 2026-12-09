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
import { useComposer } from '@/features/compose/ComposerProvider'
import type { ComposerState, TargetOverride } from '@/features/compose/state'
import { useAccess } from '@/workspace/useAccess'
import { BlockEditor } from './BlockEditor'
import { EmailPreview } from './EmailPreview'
import { TestSendButton } from './TestSendButton'
import {
  defaultEmailLanguage,
  draftIndexOfStored,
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
}

let nextKey = 0
const itemOf = (block: DraftBlock): Item => ({ key: ++nextKey, block })
const itemsOf = (blocks: readonly DraftBlock[]) => blocks.map(itemOf)

/** The block types "Add block" offers first; raw HTML sits apart, under "Advanced". */
const BASIC: EmailBlock['type'][] = ['heading', 'text', 'image', 'button', 'divider']

/** The blocks an account's email stores, or those a new email starts with. */
function storedBlocksOf(state: ComposerState, account: string): EmailBlock[] {
  const email = account in state.overrides ? state.overrides[account].patch.email : null
  return email?.blocks ?? emptyDocument('en-US').blocks
}

/** The stored block a violation's path names (`email.blocks[2].alt` is 2), or null for any other path. */
function storedIndexOf(path: string | null | undefined): number | null {
  const m = /^email\.blocks\[(\d+)\]/.exec(path ?? '')
  return m ? Number(m[1]) : null
}

/**
 * An email target's document: subject, preview text, language, and the body's blocks. The blocks live here as drafts,
 * so an image not picked yet or a button whose link is half typed can sit in place; only finished blocks are written
 * to the target's override, and while any is unfinished the composer cannot save or publish.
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
    return kept && sameBlocks(storedBlocks(kept.map((i) => i.block)), doc.blocks) ? kept : itemsOf(doc.blocks)
  })
  // The stored blocks last seen: when they change from outside (a reload, an undo), the drafts follow them.
  const [seen, setSeen] = useState<EmailBlock[]>(() => doc.blocks)
  const drafts = items.map((item) => item.block)
  if (!sameBlocks(seen, doc.blocks)) {
    setSeen(doc.blocks)
    if (!sameBlocks(storedBlocks(drafts), doc.blocks)) setItems(itemsOf(doc.blocks))
  }

  /** Writes the whole document: a new email is not a change until this first runs. */
  const write = (next: Item[], fields: Partial<Omit<EmailDocument, 'blocks'>> = {}) => {
    const now = current().overrides[account.id] ?? EMPTY
    const base = now.patch.email ?? fallback
    const blocks = storedBlocks(next.map((item) => item.block))
    setItems(next)
    setSeen(blocks)
    dispatch({
      type: 'setOverride',
      account: account.id,
      override: { patch: { ...now.patch, email: { ...base, ...fields, blocks } }, options: now.options },
    })
  }

  const unfinished = drafts.filter((b) => !isComplete(b)).length
  const reason = unfinished > 0 ? t('editor.blocked', { count: unfinished, name: account.display_name }) : null
  // Unfinished work stays above the tabs, and keeps holding back save and publish while this editor is not shown; the
  // composer drops both when the account leaves the post or a reload stores other blocks.
  useEffect(() => {
    const projection = storedBlocks(items.map((i) => i.block))
    keepDrafts(
      blockerKey,
      unfinished > 0
        ? { value: items, account: account.id, fits: (s) => sameBlocks(projection, storedBlocksOf(s, account.id)) }
        : null,
    )
    setBlocker(blockerKey, reason, account.id)
  }, [keepDrafts, setBlocker, blockerKey, items, unfinished, reason, account.id])

  const byDraft = new Map<number, Violation[]>()
  for (const v of violations) {
    const index = storedIndexOf(v.path)
    const draft = index === null ? null : draftIndexOfStored(drafts, index)
    if (draft !== null) byDraft.set(draft, [...(byDraft.get(draft) ?? []), v])
  }
  const subjectProblems = violations.filter((v) => v.path?.startsWith('email.subject'))
  const dir = EMAIL_LANGUAGE_DIR[doc.language]
  // What the preview and a test send show: the finished blocks only.
  const sendable = useMemo<EmailDocument>(() => ({ ...doc, blocks: storedBlocks(drafts) }), [doc, drafts])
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
        {/* The body is the email's, not the app's: it runs in the document's own language and direction. */}
        <div lang={doc.language} dir={dir}>
          <ol aria-label={t('editor.blocks')} className="flex flex-col gap-3">
            {items.map(({ key, block }, i) => (
              <BlockEditor
                key={key}
                block={block}
                n={i + 1}
                first={i === 0}
                last={i === items.length - 1}
                readOnly={readOnly}
                violations={byDraft.get(i)}
                previewId={readOnly ? undefined : emailPreviewId(account.id)}
                onChange={(next) => {
                  write(items.map((item, j) => (j === i ? { key, block: next } : item)))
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
        </div>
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
        <div className="flex min-w-0 flex-col gap-4 xl:sticky xl:top-4 xl:self-start">
          <EmailPreview account={account.id} doc={sendable} options={options} leftOut={unfinished} />
          <TestSendButton account={account.id} doc={sendable} />
        </div>
      )}
    </section>
  )
}
