import i18next from 'i18next'
import { useMemo } from 'react'
import { useTranslation } from 'react-i18next'
import { DataTable } from '@/components/kit/DataTable'
import type { SchemaFieldSpec } from '@/components/kit/schema'
import { columnHelper } from '@/components/kit/tableColumns'
import { Badge } from '@/components/ui/badge'
import { useFormat } from '@/i18n/useFormat'
import { useListParams } from '@/lib/listParams'
import type { AccountImport } from './queries'
import { IMPORT_STATUSES } from './statuses'
import { violationParams } from './violationParams'

type Row = AccountImport['rows'][number]

/** A row that was connected says so: `ok` is also what a check calls a row it could connect. */
function rowStatus(importDto: AccountImport, row: Row): Row['status'] | 'connected' {
  return importDto.commit && row.status === 'ok' && row.account_ids.length > 0 ? 'connected' : row.status
}

type Shown = ReturnType<typeof rowStatus>

/** The count badges, in order: `connected` reads next to `ok`, the rows a connecting run has not reached yet. */
const SHOWN: Shown[] = IMPORT_STATUSES.flatMap((s): Shown[] => (s === 'ok' ? ['connected', 'ok'] : [s]))

/**
 * How many rows read each way, counted from the rows with the same rule the table uses, so a badge and the
 * rows under it never disagree. The server's counts are the same tally of `status`, which cannot tell a row
 * a connecting run has connected from one it has not reached.
 */
function shownCounts(importDto: AccountImport): Map<Shown, number> {
  const counts = new Map<Shown, number>()
  for (const r of importDto.rows) {
    const s = rowStatus(importDto, r)
    counts.set(s, (counts.get(s) ?? 0) + 1)
  }
  return counts
}

const translate = i18next.t.bind(i18next) as (key: string, params?: object) => string

/**
 * A violation code in words: the shared catalog first, then the one code only an import raises. A limit the schema
 * does not state (the server's own caps) has no number to show, so its message says it without one, never a raw
 * placeholder.
 */
function violationText(code: string, params: Record<string, string | number>): string {
  const named = { ...params, name: 'name' in params ? params.name : translate('accounts:importThisField') }
  if (i18next.exists(`violations:${code}`)) {
    const text = translate(`violations:${code}`, named)
    if (!text.includes('{{')) return text
    if (i18next.exists(`accounts:importUnstated.${code}`)) return translate(`accounts:importUnstated.${code}`, named)
    return translate('accounts:importInvalid', named)
  }
  return code === 'malformed_row' ? translate('accounts:importMalformed') : code
}

/** The per-row report of an import and how many rows ended each way. Never shows a cell value. */
export function ImportReport({ importDto, fields }: { importDto: AccountImport; fields: SchemaFieldSpec[] }) {
  const { t } = useTranslation('accounts')
  const { number } = useFormat()
  const list = useListParams()
  const rows = importDto.rows
  const shown = rows.slice((list.page - 1) * list.pageSize, list.page * list.pageSize)
  const counts = useMemo(() => shownCounts(importDto), [importDto])

  const columns = useMemo(() => {
    const col = columnHelper<Row>()
    return col.columns([
      col.display({
        id: 'line',
        header: t('import.col.line'),
        meta: { ltr: true },
        cell: ({ row: { original: r } }) => number(r.line),
      }),
      col.display({
        id: 'status',
        header: t('import.col.status'),
        cell: ({ row: { original: r } }) => t(`importStatus.${rowStatus(importDto, r)}`),
      }),
      col.display({
        id: 'problem',
        header: t('import.col.problem'),
        meta: { className: 'whitespace-normal' },
        cell: ({ row: { original: r } }) =>
          r.violations.length === 0 ? null : (
            <ul className="list-disc ps-4">
              {r.violations.map((v) => (
                <li key={v}>
                  {violationText(
                    v,
                    violationParams(
                      r.field ?? null,
                      fields.find((f) => f.name === r.field),
                    ),
                  )}
                </li>
              ))}
            </ul>
          ),
      }),
      col.display({
        id: 'field',
        header: t('import.col.field'),
        meta: { ltr: true },
        cell: ({ row: { original: r } }) => r.field ?? '',
      }),
    ])
  }, [t, number, importDto, fields])

  return (
    <section aria-labelledby="report-title" className="flex flex-col gap-3">
      <h2 id="report-title" className="font-display text-xl font-semibold">
        {t('import.report')}
      </h2>
      <ul className="flex flex-wrap gap-2" aria-label={t('import.counts')}>
        {SHOWN.filter((s) => (counts.get(s) ?? 0) > 0).map((s) => (
          <li key={s}>
            <Badge variant="secondary">
              {t(`importStatus.${s}`)}: {number(counts.get(s) ?? 0)}
            </Badge>
          </li>
        ))}
      </ul>
      <DataTable
        columns={columns}
        data={shown}
        getRowId={(r) => String(r.row)}
        label={t('import.report')}
        empty={<p className="text-sm text-muted-foreground">{t('import.noRows')}</p>}
        pagination={list.paging(rows.length)}
      />
    </section>
  )
}
