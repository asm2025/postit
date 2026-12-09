/** How much of the file is read for the preview; the server reads the header from the same first 64 KiB. */
export const HEAD_BYTES = 64 * 1024

export type Delimiter = ',' | ';'

export interface HeaderProblem {
  problem: 'duplicate_header' | 'empty_header'
  name: string
}

export interface CsvPreview {
  headers: string[]
  rows: string[][]
  delimiter: Delimiter
  problems: HeaderProblem[]
}

/** The characters after which the export puts a `'` so a spreadsheet does not run the cell as a formula. */
const FORMULA_STARTS = ['=', '+', '-', '@', '\t', '\r']

/**
 * Undoes the export's formula escape the way the server's `unescape` does: one leading `'` is removed when what
 * follows, past any further `'`, starts with `=`, `+`, `-`, `@`, a tab, or a carriage return.
 */
export function unescapeHeader(cell: string): string {
  if (!cell.startsWith("'")) return cell
  const rest = cell.slice(1)
  const plain = rest.replace(/^'+/, '')
  return FORMULA_STARTS.some((c) => plain.startsWith(c)) ? rest : cell
}

/** `;` when the header line has more semicolons than commas outside quotes, else `,`: the server's rule. */
function sniffDelimiter(headerLine: string): Delimiter {
  let commas = 0
  let semicolons = 0
  let quoted = false
  for (const ch of headerLine) {
    if (ch === '"') quoted = !quoted
    else if (ch === ',' && !quoted) commas += 1
    else if (ch === ';' && !quoted) semicolons += 1
  }
  return semicolons > commas ? ';' : ','
}

/** RFC 4180 records: quoted cells, doubled quotes, newlines inside quotes, CRLF or LF. Blank lines are skipped. */
function parseRecords(text: string, delimiter: Delimiter): string[][] {
  const records: string[][] = []
  let row: string[] = []
  let cell = ''
  let quoted = false
  let touched = false
  const endRow = () => {
    row.push(cell)
    // A line with nothing on it is not a record, as the server's reader sees it.
    if (touched || row.length > 1 || row[0] !== '') records.push(row)
    row = []
    cell = ''
    touched = false
  }
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i]
    if (quoted) {
      if (ch === '"') {
        if (text[i + 1] === '"') {
          cell += '"'
          i += 1
        } else quoted = false
      } else cell += ch
    } else if (ch === '"' && cell === '') {
      quoted = true
      touched = true
    } else if (ch === delimiter) {
      row.push(cell)
      cell = ''
      touched = true
    } else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && text[i + 1] === '\n') i += 1
      endRow()
    } else {
      cell += ch
      touched = true
    }
  }
  if (touched || cell !== '' || row.length > 0) endRow()
  return records
}

function headerProblems(headers: string[]): HeaderProblem[] {
  const problems: HeaderProblem[] = []
  const seen = new Map<string, number>()
  for (const header of headers) {
    if (header === '') {
      problems.push({ problem: 'empty_header', name: '' })
      continue
    }
    const name = unescapeHeader(header)
    seen.set(name, (seen.get(name) ?? 0) + 1)
  }
  for (const [name, count] of seen) if (count > 1) problems.push({ problem: 'duplicate_header', name })
  return problems
}

/**
 * Reads the head of a contact file for the mapping screen: its header names and the first `rows` data rows. Only the
 * first 64 KiB is read, so a large file costs nothing; a row cut off at that edge is dropped. The preview is never
 * sent: the server reads the file itself and decides.
 */
export async function previewCsv(file: File, rows = 5): Promise<CsvPreview> {
  const head = file.slice(0, HEAD_BYTES)
  let text = new TextDecoder('utf-8').decode(await head.arrayBuffer())
  if (text.startsWith('﻿')) text = text.slice(1)
  const newline = text.indexOf('\n')
  const delimiter = sniffDelimiter(newline < 0 ? text : text.slice(0, newline))
  const records = parseRecords(text, delimiter)
  if (file.size > HEAD_BYTES && records.length > 1) records.pop()
  const headers = (records[0] ?? []).map((h) => h.trim())
  return { headers, rows: records.slice(1, 1 + rows), delimiter, problems: headerProblems(headers) }
}
