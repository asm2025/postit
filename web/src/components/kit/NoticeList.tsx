import { useTranslation } from 'react-i18next'
import type { components } from '@/api/schema'
import type { Account } from '@/features/accounts/queries'
import { usePlatforms } from '@/features/platforms/queries'
import { useFormat } from '@/i18n/useFormat'
import { formatBytes } from '@/lib/format'
import type { AppLocale } from '@/i18n/locales'
import { formatLocale } from '@/i18n/locales'
import { PlatformBadge } from './PlatformBadge'

export type PostNotice = components['schemas']['PostNotice']
type TargetReport = components['schemas']['TargetReportDto']

const BYTE_UNITS = ['byte', 'kilobyte', 'megabyte', 'gigabyte', 'terabyte'] as const

/** A file size in decimal (1 MB = 1,000,000 bytes) steps, matching the platform limits the API reports. */
function formatNoticeBytes(bytes: number, locale: AppLocale): string {
  const value = Math.max(0, bytes)
  if (value < 1_000) return formatBytes(value, locale)
  let size = value
  let unit = 0
  while (Math.round(size * 10) / 10 >= 1_000 && unit < BYTE_UNITS.length - 1) {
    size /= 1_000
    unit += 1
  }
  return new Intl.NumberFormat(formatLocale(locale), {
    style: 'unit',
    unit: BYTE_UNITS[unit],
    unitDisplay: 'short',
    maximumFractionDigits: 1,
  }).format(size)
}

function formatMegapixels(pixels: number, locale: AppLocale): string {
  const value = Math.max(0, pixels) / 1_000_000
  const shown = new Intl.NumberFormat(formatLocale(locale), { maximumFractionDigits: 1 }).format(value)
  // The plural agrees with the value the user sees, not the unrounded one (1.04 MP shows "1").
  const rounded = Math.round(value * 10) / 10
  return `${shown} ${rounded === 1 ? 'megapixel' : 'megapixels'}`
}

/** The position of the photo a notice path names, one-based. */
function photoNumber(path: string | null | undefined): number {
  const media = /^media\[(\d+)\]$/.exec(path ?? '')
  if (media) return Number(media[1]) + 1
  // Email block indices count all blocks, not just photos. No email format enables
  // `shrink_images` today, so this path cannot occur; it keeps a sensible number if one does.
  const block = /^email\.blocks\[(\d+)\]$/.exec(path ?? '')
  if (block) return Number(block[1]) + 1
  return 1
}

function NoticeItem({ notice, platform }: { notice: PostNotice; platform: string }) {
  const { t } = useTranslation('violations')
  const { locale } = useFormat()
  if ((notice.code as string) !== 'image_will_shrink') return null
  const params = (notice.params ?? {}) as Record<string, unknown>
  // The sentence names one limit. With both over, the byte limit is the one shown.
  const pixelLimit =
    typeof params.max_bytes !== 'number' && typeof params.max_pixels === 'number' ? params.max_pixels : null
  const size =
    pixelLimit !== null
      ? formatMegapixels(Number(params.pixels ?? 0), locale)
      : formatNoticeBytes(Number(params.bytes ?? 0), locale)
  const limit =
    pixelLimit !== null
      ? formatMegapixels(pixelLimit, locale)
      : formatNoticeBytes(Number(params.max_bytes ?? 0), locale)
  return (
    <li className="text-sm">
      {t('image_will_shrink', {
        n: photoNumber(notice.path),
        platform,
        size,
        limit,
      })}
    </li>
  )
}

/** The notices for one account's target, without a heading. */
export function NoticeLines({
  notices,
  platform,
  className,
}: {
  notices?: readonly PostNotice[]
  /** The platform's display name, from the API; the sentence waits until it is known. */
  platform?: string
  className?: string
}) {
  if (!platform || !notices || notices.length === 0) return null
  return (
    <ul className={className ?? 'flex flex-col gap-1.5 ps-1'}>
      {notices.map((notice, i) => (
        <NoticeItem key={i} notice={notice} platform={platform} />
      ))}
    </ul>
  )
}

interface Props {
  /** One report per target. */
  targets?: readonly TargetReport[]
  accounts: readonly Pick<Account, 'id' | 'display_name' | 'platform'>[]
}

/** Facts the user should know about a post's targets: one group per account that has one. */
export function NoticeList({ targets = [], accounts }: Props) {
  const { t } = useTranslation('compose')
  const platforms = usePlatforms()
  const groups = targets.filter((r) => (r.notices ?? []).length > 0)
  if (groups.length === 0) return null
  return (
    <div className="flex flex-col gap-3" role="group" aria-label={t('notices')}>
      {groups.map((report) => {
        const account = accounts.find((a) => a.id === report.account_id)
        const platform = account ? platforms.data?.find((p) => p.platform === account.platform) : undefined
        return (
          <section key={report.account_id} className="flex flex-col gap-1.5">
            <h3 className="flex items-center gap-2 text-sm font-semibold">
              {platform && <PlatformBadge platform={platform} size="sm" showName={false} />}
              <bdi dir="auto">{account?.display_name ?? t('unknownAccount')}</bdi>
            </h3>
            <NoticeLines notices={report.notices} platform={platform?.display_name} />
          </section>
        )
      })}
    </div>
  )
}
