import { useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { useSearchParams } from 'react-router'
import { ApiError, messageFor } from '@/api/errors'
import { DataTable } from '@/components/kit/DataTable'
import { ErrorText } from '@/components/kit/ErrorText'
import { FormField } from '@/components/kit/FormField'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { PageHeader } from '@/components/kit/PageHeader'
import { ProgressBar } from '@/components/kit/ProgressBar'
import { columnHelper } from '@/components/kit/tableColumns'
import { Button } from '@/components/ui/button'
import { Checkbox } from '@/components/ui/checkbox'
import { useFormat } from '@/i18n/useFormat'
import { useAllContactLists, type ContactImport } from '../queries'
import { ColumnMapper } from './ColumnMapper'
import { guessColumnMap, mappedHeaders, toColumnMap, type ColumnMap, type ImportOptions } from './columnMap'
import { previewCsv, unescapeHeader, type CsvPreview } from './csvPreview'
import { useContactImport, useStartContactImport } from './queries'

/** The rows the mapping screen shows. */
const PREVIEW_ROWS = 5

/**
 * Imports contacts from a CSV file the owner picked: the head of the file is previewed in the browser (never sent),
 * the owner maps its columns and attests consent, and the server reads the file. The file, its rows, and the
 * addresses stay in this component's state; only the import's ID is in the URL.
 */
export function ImportContactsPage() {
  const { t } = useTranslation('contacts')
  const { number, bytes } = useFormat()
  const [params, setParams] = useSearchParams()
  const importId = params.get('import')
  const current = useContactImport(importId)
  const start = useStartContactImport()
  const lists = useAllContactLists()

  const [file, setFile] = useState<File | null>(null)
  const [preview, setPreview] = useState<CsvPreview | null>(null)
  const [previewFailed, setPreviewFailed] = useState(false)
  const [map, setMap] = useState<ColumnMap>({ email: '', consent_source: '', fields: {} })
  const [listId, setListId] = useState('')
  const [attested, setAttested] = useState(false)
  const [startAgain, setStartAgain] = useState(false)
  // Which file the preview in flight belongs to, so a slow read of an earlier pick cannot overwrite a later one.
  const pickSeq = useRef(0)
  // The Idempotency-Key for the current file and options: made once, replaced when either changes.
  const keyed = useRef({ signature: '', key: '' })

  const options: ImportOptions = {
    attest_consent: attested,
    ...(listId ? { list_id: listId } : {}),
    columns: toColumnMap(map),
  }

  const pick = (picked: File | null) => {
    pickSeq.current += 1
    const seq = pickSeq.current
    setFile(picked)
    setPreview(null)
    setPreviewFailed(false)
    setStartAgain(false)
    start.reset()
    keyed.current = { signature: '', key: '' }
    // A new file starts a new import: the one the URL named is no longer what the page is about.
    if (importId !== null) {
      setParams(
        (now) => {
          const next = new URLSearchParams(now)
          next.delete('import')
          return next
        },
        { replace: true },
      )
    }
    if (!picked) return
    previewCsv(picked, PREVIEW_ROWS).then(
      (read) => {
        if (pickSeq.current !== seq) return
        setPreview(read)
        setMap(guessColumnMap(read.headers))
      },
      () => {
        if (pickSeq.current === seq) setPreviewFailed(true)
      },
    )
  }

  const duplicated = new Set(
    (preview?.problems ?? []).filter((p) => p.problem === 'duplicate_header').map((p) => p.name),
  )
  const ambiguous = mappedHeaders(map).some((h) => duplicated.has(unescapeHeader(h)))
  const unnamedField = Object.values(map.fields ?? {}).some((name) => name.trim() === '')
  const ready =
    file !== null &&
    preview !== null &&
    map.email !== '' &&
    map.consent_source !== '' &&
    attested &&
    !ambiguous &&
    !unnamedField

  const run = () => {
    if (!file || !ready) return
    const signature = JSON.stringify([file.name, file.size, file.lastModified, options])
    if (keyed.current.signature !== signature) keyed.current = { signature, key: crypto.randomUUID() }
    setStartAgain(false)
    start.mutate(
      { file, options, idempotencyKey: keyed.current.key },
      {
        onSuccess: (started) => {
          const next = new URLSearchParams(params)
          next.set('import', started.id)
          setParams(next, { replace: true })
        },
        onError: (e) => {
          if (e instanceof ApiError && e.code === 'idempotency_key_reused') {
            // The key was used for other options: make a fresh one on the next start.
            keyed.current = { signature: '', key: '' }
            setStartAgain(true)
          }
        },
      },
    )
  }

  const startError = start.error ? startMessage(start.error, t, bytes) : null
  const importDto = current.data
  const previewColumns = (() => {
    const col = columnHelper<string[]>()
    return col.columns(
      (preview?.headers ?? []).map((header, i) =>
        col.display({
          id: String(i),
          header: () => <bdi dir="auto">{header}</bdi>,
          meta: { className: 'whitespace-normal break-all' },
          cell: ({ row: { original: cells } }) => <bdi dir="auto">{cells[i] ?? ''}</bdi>,
        }),
      ),
    )
  })()

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={t('import.title')}>
        <p className="text-sm text-muted-foreground">{t('import.intro')}</p>
      </PageHeader>

      <section className="flex max-w-3xl flex-col gap-4">
        <FormField label={t('import.file')}>
          <input
            type="file"
            accept=".csv,text/csv"
            className="text-sm"
            onChange={(e) => {
              pick(e.target.files?.[0] ?? null)
            }}
          />
        </FormField>
        <p className="text-sm text-muted-foreground">{t('import.fileHint')}</p>
        {file && !preview && !previewFailed && <p className="text-sm">{t('import.previewReading')}</p>}
        <ErrorText error={previewFailed ? t('import.previewFailed') : null} />

        {preview && (
          <>
            <section className="flex flex-col gap-2">
              <h2 className="text-lg font-semibold">{t('import.preview')}</h2>
              <p className="text-sm text-muted-foreground">{t('import.previewNote', { count: PREVIEW_ROWS })}</p>
              <ul className="flex flex-col gap-1 text-sm text-destructive">
                {preview.problems.map((p, i) => (
                  <li key={`${p.problem}-${p.name}-${String(i)}`}>
                    {t(`import.problems.${p.problem}`, { name: p.name })}
                  </li>
                ))}
              </ul>
              <DataTable
                columns={previewColumns}
                data={preview.rows}
                label={t('import.preview')}
                empty={<p className="text-sm text-muted-foreground">{t('import.previewEmpty')}</p>}
              />
            </section>

            <section className="flex flex-col gap-3">
              <h2 className="text-lg font-semibold">{t('import.map.title')}</h2>
              <ColumnMapper headers={preview.headers} value={map} onChange={setMap} />
            </section>
          </>
        )}
        <FormField label={t('import.list')}>
          <OptionSelect
            aria-label={t('import.list')}
            value={listId}
            anyLabel={t('import.listAny')}
            options={(lists.data ?? []).map((l) => ({ value: l.id, label: l.name }))}
            onChange={setListId}
          />
        </FormField>

        <div className="flex items-start gap-2.5">
          <Checkbox
            id="import-attest"
            checked={attested}
            onCheckedChange={(on) => {
              setAttested(on === true)
            }}
          />
          <label htmlFor="import-attest" className="text-sm">
            {t('import.attest')}
          </label>
        </div>

        <div>
          <Button disabled={!ready || start.isPending} onClick={run}>
            {start.isPending ? t('import.starting') : startAgain ? t('import.startAgain') : t('import.start')}
          </Button>
        </div>
        <ErrorText error={startError} />
      </section>

      <ErrorText error={current.isError ? messageFor(current.error) : null} />
      {importDto && <ImportState importDto={importDto} number={number} />}
    </div>
  )
}

type T = ReturnType<typeof useTranslation<'contacts'>>['t']

/** An upload's refusal in words: its own message for each code the route answers, else the common one. */
function startMessage(error: unknown, t: T, bytes: (n: number) => string): string {
  if (error instanceof ApiError) {
    switch (error.code) {
      case 'consent_attestation_required':
      case 'csv_too_large':
      case 'request_timeout':
      case 'idempotency_in_progress':
      case 'idempotency_key_reused':
        return t(`import.error.${error.code}`)
      case 'csv_invalid':
        // The server's detail says which mapped header was missing, when it says.
        return error.detail ? `${t('import.error.csv_invalid')} ${error.detail}` : t('import.error.csv_invalid')
      case 'payload_too_large':
        if (error.maxBytes !== undefined) return t('import.error.payload_too_large', { size: bytes(error.maxBytes) })
        break
    }
  }
  return messageFor(error)
}

function ImportState({ importDto, number }: { importDto: ContactImport; number: (n: number) => string }) {
  const { t } = useTranslation('contacts')
  const entries = importDto.report.entries ?? []
  const totals = Object.entries(importDto.report.totals ?? {})
  const limit = importDto.report.limit ?? null
  // Why a row was rejected; a row refused for the contacts cap names the cap when the report has it.
  const reason = (code: string) =>
    code === 'contact_limit_exceeded' && limit !== null
      ? t('import.limitReason', { limit: number(limit) })
      : t(`importRejection.${code as keyof (typeof import('@/i18n/en-US/contacts.json'))['importRejection']}`)
  const done = importDto.rows_ok + importDto.rows_rejected
  const columns = (() => {
    const col = columnHelper<(typeof entries)[number]>()
    return col.columns([
      col.display({ id: 'row', header: t('import.reportRow'), cell: ({ row: { original: e } }) => number(e.row) }),
      col.display({
        id: 'why',
        header: t('import.reportReason'),
        meta: { className: 'whitespace-normal' },
        cell: ({ row: { original: e } }) => reason(e.code),
      }),
    ])
  })()
  return (
    <section aria-label={t('import.status')} className="flex max-w-3xl flex-col gap-3">
      {importDto.status === 'processing' && (
        <>
          <p className="font-medium">{t('import.processing')}</p>
          <ProgressBar value={done} max={importDto.rows_total} label={t('import.progress')} />
          <p className="text-sm text-muted-foreground">
            {t('import.progressText', { done: number(done), total: number(importDto.rows_total) })}
          </p>
        </>
      )}
      {importDto.status === 'completed' && <p className="font-medium">{t('import.finished')}</p>}
      {importDto.status === 'failed' && (
        <p role="alert" className="text-sm text-destructive">
          {t('import.failed')}
        </p>
      )}
      <ul className="flex flex-col gap-0.5 text-sm">
        <li>{t('import.imported', { count: importDto.rows_ok })}</li>
        <li>{t('import.rejected', { count: importDto.rows_rejected })}</li>
        <li className="text-muted-foreground">{t('import.total', { count: importDto.rows_total })}</li>
      </ul>
      {entries.length > 0 && (
        <>
          <p className="text-sm text-muted-foreground">{t('import.reportRowNote')}</p>
          <DataTable columns={columns} data={entries} label={t('import.report')} />
          {entries.length < importDto.rows_rejected && (
            <p className="text-sm text-muted-foreground">{t('import.reportTruncated', { count: entries.length })}</p>
          )}
        </>
      )}
      {totals.length > 0 && (
        <div className="flex flex-col gap-1 text-sm">
          <h2 className="font-medium">{t('import.reportTotals')}</h2>
          <ul>
            {totals.map(([code, count]) => (
              <li key={code}>
                {reason(code)}: {number(count)}
              </li>
            ))}
          </ul>
        </div>
      )}
    </section>
  )
}
