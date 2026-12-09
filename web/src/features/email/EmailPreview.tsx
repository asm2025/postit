import { LoaderCircle } from 'lucide-react'
import { useId, useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { ViolationList, type Violation } from '@/components/kit/ViolationList'
import { Label } from '@/components/ui/label'
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { ErrorText } from '@/components/kit/ErrorText'
import { ApiError } from '@/api/errors'
import { useConfig } from '@/config/ConfigContext'
import { cn } from '@/lib/utils'
import { emailPreviewId, hasRawHtmlImage, type EmailDocument } from './blocks'
import { usePreview } from './queries'

type Width = 'desktop' | 'phone'

/** The frame's width in pixels: the email's own body is 600 px wide; a phone is 375. */
const WIDTH: Record<Width, number> = { desktop: 600, phone: 375 }
const WIDTH_CLASS: Record<Width, string> = { desktop: '[inline-size:600px]', phone: '[inline-size:375px]' }

interface Props {
  account: string
  /** The finished blocks only. */
  doc: EmailDocument
  /** The target's options, the audience included. */
  options: Record<string, unknown>
  /** How many unfinished blocks are not in `doc`. */
  leftOut: number
}

/**
 * The email as one recipient would get it, drawn from the server's own render in a sandboxed frame: no scripts, no
 * same-origin access, no referrer. Links do not open (the app's policy forbids framing other documents).
 */
export function EmailPreview({ account, doc, options, leftOut }: Props) {
  const { t } = useTranslation('email')
  const id = useId()
  const [width, setWidth] = useState<Width>('desktop')
  const { preview, loading, error, pausedSeconds } = usePreview(account, doc, options)
  const { runtime } = useConfig()
  const foreignImage = useMemo(
    () => hasRawHtmlImage(doc, [window.location.origin, runtime.API_BASE_URL]),
    [doc, runtime.API_BASE_URL],
  )

  // A refusal that lists rules; any other failure (a disconnected account, say) is an error of its own.
  const refused =
    error instanceof ApiError && error.code === 'validation_failed' && error.violations.length > 0 ? error : null
  const violations: Violation[] = refused ? (refused.violations as Violation[]) : (preview?.violations ?? [])
  const otherError = error && !refused ? error : null
  // As the server filled it, with sample merge values, once a preview is in; the draft's own text until then.
  const inboxPreheader = preview ? preview.preheader : doc.preheader
  return (
    <section id={emailPreviewId(account)} aria-labelledby={`${id}-heading`} className="flex min-w-0 flex-col gap-3">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h3 id={`${id}-heading`} className="text-sm font-semibold">
          {t('preview.heading')}
        </h3>
        <RadioGroup
          aria-label={t('preview.width')}
          orientation="horizontal"
          className="flex items-center gap-4"
          value={width}
          onValueChange={(v) => {
            setWidth(v as Width)
          }}
        >
          {(['desktop', 'phone'] as const).map((w) => (
            <div key={w} className="flex items-center gap-2">
              <RadioGroupItem value={w} id={`${id}-${w}`} />
              <Label htmlFor={`${id}-${w}`}>{t(`preview.${w}`)}</Label>
            </div>
          ))}
        </RadioGroup>
      </div>

      {/* The inbox line: what a reader sees before opening the email. */}
      <div className="rounded-lg border border-line bg-muted/40 px-3 py-2 text-sm">
        <p data-inbox-subject className="truncate font-medium" dir="auto">
          {preview?.subject ?? doc.subject}
        </p>
        {inboxPreheader && (
          <p data-inbox-preheader className="truncate text-muted-foreground" dir="auto">
            {inboxPreheader}
          </p>
        )}
      </div>

      <div role="status" className="flex flex-col gap-1 text-sm text-muted-foreground">
        {pausedSeconds > 0 && <p>{t('preview.paused', { seconds: pausedSeconds })}</p>}
        {preview === null && loading && (
          <p className="flex items-center gap-2">
            <LoaderCircle aria-hidden="true" className="size-4 animate-spin" />
            {t('preview.loading')}
          </p>
        )}
        {leftOut > 0 && <p>{t('preview.leftOut', { count: leftOut })}</p>}
      </div>

      <Tabs defaultValue="html">
        <TabsList>
          <TabsTrigger value="html">{t('preview.tabHtml')}</TabsTrigger>
          <TabsTrigger value="text">{t('preview.tabText')}</TabsTrigger>
        </TabsList>
        <TabsContent value="html" className="flex flex-col gap-2">
          {preview && (
            <div data-dimmed={refused ? '' : undefined} className={cn('overflow-x-auto', refused && 'opacity-50')}>
              <iframe
                title={t('preview.title')}
                sandbox=""
                srcDoc={preview.html}
                referrerPolicy="no-referrer"
                data-width={WIDTH[width]}
                className={cn('mx-auto block h-[520px] rounded-lg border border-line bg-white', WIDTH_CLASS[width])}
              />
            </div>
          )}
          {refused && <p className="text-sm text-muted-foreground">{t('preview.stale')}</p>}
        </TabsContent>
        <TabsContent value="text">
          {preview && (
            <pre
              dir="auto"
              className={cn(
                'max-h-[520px] overflow-auto rounded-lg border border-line p-3 text-sm whitespace-pre-wrap',
                refused && 'opacity-50',
              )}
            >
              {preview.text}
            </pre>
          )}
        </TabsContent>
      </Tabs>

      {violations.length > 0 && <ViolationList violations={violations} accounts={[]} />}
      <ErrorText error={otherError} />
      {otherError instanceof ApiError && otherError.status === 422 && (
        <p className="text-sm text-muted-foreground">
          {otherError.reason === 'account_disconnected' ? t('preview.disconnected') : t('preview.unavailable')}
        </p>
      )}

      <p className="text-xs text-muted-foreground">{t('preview.linksHint')}</p>
      {foreignImage && <p className="text-xs text-muted-foreground">{t('preview.imagesHint')}</p>}
    </section>
  )
}
