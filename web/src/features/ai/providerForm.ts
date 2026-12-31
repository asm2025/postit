import type { AiTestResult } from './queries'

/**
 * What `/ai/:id`, or `/setup` for a provider added from the wizard, receives when a provider was just added: its
 * first connection test, `null` when the test itself could not run.
 */
export interface JustAdded {
  test: AiTestResult | null
}

/** A key pasted from a website often carries spaces or a line break; none belongs to a key. */
export function cleanKey(raw: string): string {
  return raw.replace(/\s+/g, '')
}
