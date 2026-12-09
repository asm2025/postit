/// <reference types="node" />
import { readFileSync } from 'node:fs'
import path from 'node:path'
import enDns from './en-US/dns.json'

const dir = import.meta.dirname
const spec = JSON.parse(readFileSync(path.join(dir, '../../../backend/openapi.json'), 'utf8')) as {
  components: { schemas: { DomainFindingCode: { enum: string[] } } }
}
const codes = spec.components.schemas.DomainFindingCode.enum

/** `dkim_unknown` reads two ways, picked by whether a selector was sent. */
const VARIANTS: Record<string, string[]> = {
  dkim_unknown: ['dkim_unknown_no_selector', 'dkim_unknown_failed'],
}
const keys = codes.flatMap((c) => VARIANTS[c] ?? [c])

it('every DNS finding code has a title and guidance', () => {
  expect(codes.length).toBeGreaterThan(0)
  for (const key of keys) {
    const entry = (enDns.finding as Record<string, { title?: string; guidance?: string } | undefined>)[key]
    expect(entry?.title?.trim(), `${key}.title`).toBeTruthy()
    expect(entry?.guidance?.trim(), `${key}.guidance`).toBeTruthy()
  }
})

it('has no entry for a code the API does not send', () => {
  for (const key of Object.keys(enDns.finding)) expect(keys, key).toContain(key)
})
