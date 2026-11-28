import type { ReactNode } from 'react'
import { SchemaForm } from '@/components/kit/SchemaForm'
import { initialValues, submittedValues, type SchemaFieldSpec } from '@/components/kit/schema'

/**
 * The options after the form changed: the schema's own keys take the form's values, every other key stays. An
 * audience (`lists`, `tags`) lives in a direct target's options without being in the agent's schema, and a form that
 * rebuilt the object from the schema alone would drop it.
 */
export function mergeOptions(
  fields: SchemaFieldSpec[],
  options: Record<string, unknown>,
  values: Record<string, unknown>,
): Record<string, unknown> {
  const own = new Set(fields.map((f) => f.name))
  const kept = Object.fromEntries(Object.entries(options).filter(([name]) => !own.has(name)))
  return { ...kept, ...submittedValues(fields, values) }
}

/** An account's publish options, drawn from its agent's schema, written into the override's `options`. */
export function OptionsForm({
  fields,
  options,
  onChange,
  disabled,
  errors,
}: {
  fields: SchemaFieldSpec[]
  options: Record<string, unknown>
  onChange: (options: Record<string, unknown>) => void
  disabled?: boolean
  errors?: Record<string, ReactNode>
}) {
  const own = new Set(fields.map((f) => f.name))
  const values = {
    ...initialValues(fields),
    ...Object.fromEntries(Object.entries(options).filter(([name]) => own.has(name))),
  }
  return (
    <SchemaForm
      fields={fields}
      values={values}
      disabled={disabled}
      errors={errors}
      onChange={(next) => {
        onChange(mergeOptions(fields, options, next))
      }}
    />
  )
}
