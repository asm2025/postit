import { useId } from 'react'
import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { messageFor } from '@/api/errors'
import { ErrorText } from '@/components/kit/ErrorText'
import { TagInput } from '@/components/kit/TagInput'
import { ViolationList, type Violation } from '@/components/kit/ViolationList'
import { Checkbox } from '@/components/ui/checkbox'
import { Label } from '@/components/ui/label'
import type { Account } from '@/features/accounts/queries'
import { useComposer } from '@/features/compose/ComposerProvider'
import type { TargetOverride } from '@/features/compose/state'
import { useAllContactLists } from '@/features/contacts/queries'
import { useFormat } from '@/i18n/useFormat'
import { useAccess } from '@/workspace/useAccess'

/** The options keys a direct target's audience lives in; the agent's own schema does not list them. */
const LISTS = 'lists'
const TAGS = 'tags'

const EMPTY: TargetOverride = { patch: {}, options: {} }

const strings = (value: unknown): string[] =>
  Array.isArray(value) ? value.filter((v): v is string => typeof v === 'string') : []

/** The server's findings about the audience: a missing list, or a value of the wrong kind. */
const aboutAudience = (v: Violation) => v.path === `options.${LISTS}` || v.path === `options.${TAGS}`

/**
 * Who a direct target sends to: one or more of the workspace's contact lists, narrowed by tags if wanted. Written into
 * the target's `options` (`lists`, and `tags` when there are any) beside the agent's own options, which stay as they are.
 */
export function AudiencePicker({ account, violations = [] }: { account: Account; violations?: readonly Violation[] }) {
  const { t } = useTranslation('email')
  const { number } = useFormat()
  const id = useId()
  const { state, current, dispatch } = useComposer()
  const readOnly = !useAccess().atLeast('edit')
  const lists = useAllContactLists()
  const own = state.overrides[account.id] ?? EMPTY
  const chosen = strings(own.options[LISTS])
  const tags = strings(own.options[TAGS])
  const problems = violations.filter(aboutAudience)

  const write = (next: { lists?: string[]; tags?: string[] }) => {
    const now = current().overrides[account.id] ?? EMPTY
    const audience = {
      [LISTS]: next.lists ?? strings(now.options[LISTS]),
      [TAGS]: next.tags ?? strings(now.options[TAGS]),
    }
    // An empty audience key says nothing: no list is the server's `option_required`, no tag is no filter.
    const options = {
      ...Object.fromEntries(Object.entries(now.options).filter(([key]) => key !== LISTS && key !== TAGS)),
      ...Object.fromEntries(Object.entries(audience).filter(([, value]) => value.length > 0)),
    }
    const empty = Object.keys(now.patch).length === 0 && Object.keys(options).length === 0
    dispatch({ type: 'setOverride', account: account.id, override: empty ? null : { patch: now.patch, options } })
  }

  return (
    <section aria-label={t('audience.title')} className="flex flex-col gap-4">
      <h3 className="text-sm font-semibold">{t('audience.title')}</h3>
      <fieldset
        aria-describedby={`${id}-lists-help`}
        aria-invalid={problems.some((p) => p.path === `options.${LISTS}`) || undefined}
        className="flex flex-col gap-2"
      >
        <legend className="text-sm font-medium">
          {t('audience.lists')}
          <span aria-hidden="true" className="ms-0.5 text-destructive">
            *
          </span>{' '}
          <span className="sr-only">{t('audience.required')}</span>
        </legend>
        <p id={`${id}-lists-help`} className="text-xs text-muted-foreground">
          {t('audience.listsHelp')}
        </p>
        {lists.isError && <ErrorText error={messageFor(lists.error)} />}
        {lists.data?.length === 0 &&
          (readOnly ? (
            <p className="text-sm text-muted-foreground">{t('audience.noListsReadOnly')}</p>
          ) : (
            <p className="text-sm">
              <Link to="/contacts/lists" className="underline">
                {t('audience.noLists')}
              </Link>
            </p>
          ))}
        {lists.data && lists.data.length > 0 && (
          <ul className="flex flex-col gap-1.5">
            {lists.data.map((list) => (
              <li key={list.id} className="flex items-center gap-2 text-sm">
                <Checkbox
                  id={`${id}-${list.id}`}
                  disabled={readOnly}
                  checked={chosen.includes(list.id)}
                  onCheckedChange={(on) => {
                    write({ lists: on === true ? [...chosen, list.id] : chosen.filter((l) => l !== list.id) })
                  }}
                />
                <Label htmlFor={`${id}-${list.id}`} className="font-normal">
                  <bdi dir="auto">{list.name}</bdi>
                  <span className="text-xs text-muted-foreground">
                    {t('audience.members', { count: list.members, formatted: number(list.members) })}
                  </span>
                </Label>
              </li>
            ))}
          </ul>
        )}
      </fieldset>
      <div className="flex flex-col gap-1.5">
        {/* Not a label: the tag input carries its own accessible name. */}
        <p className="text-sm leading-none font-medium">{t('audience.tags')}</p>
        <TagInput
          label={t('audience.tags')}
          disabled={readOnly}
          value={tags}
          onChange={(next) => {
            write({ tags: next })
          }}
        />
        <p className="text-xs text-muted-foreground">{t('audience.tagsHelp')}</p>
      </div>
      {problems.length > 0 && <ViolationList violations={problems} accounts={[]} />}
    </section>
  )
}
