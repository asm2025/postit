import i18next from 'i18next'
import type { SchemaFieldSpec } from '@/components/kit/schema'
import { agentText } from '@/i18n/agentText'

/** The import's own limit on the `display_name` column (`DISPLAY_NAME_MAX` in `postit-oauth`'s import). */
const DISPLAY_NAME_MAX = 100

/** The kind of value a field takes, in words, for the "it should be …" of a wrong-kind message. */
const expected = (kind: 'text' | 'integer' | 'choice' | 'boolean' | 'datetime'): string =>
  i18next.t(`accounts:importExpected.${kind}`)

/**
 * What a row's violation message names: the field's label (or the name the server gave when the schema has
 * no such field), and the limits, kind, and choices the schema states for it. The server only raises a limit
 * the schema has, so a message never lacks the value it names.
 */
export function violationParams(
  named: string | null,
  spec: SchemaFieldSpec | undefined,
): Record<string, string | number> {
  const out: Record<string, string | number> = {}
  // The one column every platform takes beside its credentials, checked by the import itself.
  if (!spec && named === 'display_name') return { name: i18next.t('accounts:importDisplayName'), max: DISPLAY_NAME_MAX }
  if (spec) out.name = agentText(spec.label)
  else if (named) out.name = named
  if (!spec) return out
  const { kind } = spec
  switch (kind.type) {
    case 'string':
      if (kind.minLength !== undefined) out.min = kind.minLength
      if (kind.maxLength !== undefined) out.max = kind.maxLength
      out.expected = expected('text')
      break
    case 'multiline':
      if (kind.maxLength !== undefined) out.max = kind.maxLength
      out.expected = expected('text')
      break
    case 'integer':
      if (kind.minimum !== undefined) out.min = kind.minimum
      if (kind.maximum !== undefined) out.max = kind.maximum
      out.expected = expected('integer')
      break
    case 'enum':
      out.allowed = kind.values.map((v) => agentText(v.label)).join(', ')
      out.expected = expected('choice')
      break
    case 'boolean':
      out.expected = expected('boolean')
      break
    case 'datetime':
      out.expected = expected('datetime')
      break
  }
  return out
}
