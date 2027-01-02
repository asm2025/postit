import { useTranslation } from 'react-i18next'
import { useConfig } from '@/config/ConfigContext'
import type { LegalPages } from '@/config/runtime'

const PAGES: { key: keyof LegalPages; slug: string; label: 'legal.privacy' | 'legal.terms' | 'legal.dataDeletion' }[] =
  [
    { key: 'privacy', slug: 'privacy', label: 'legal.privacy' },
    { key: 'terms', slug: 'terms', label: 'legal.terms' },
    { key: 'data_deletion', slug: 'data-deletion', label: 'legal.dataDeletion' },
  ]

/** The deployment's configured legal pages, as quiet footer links. */
export function LegalLinks({ className }: { className?: string }) {
  const { runtime, auth } = useConfig()
  const { t } = useTranslation()
  const enabled = PAGES.filter((page) => auth.legal[page.key])
  if (enabled.length === 0) return null
  return (
    <footer className={className}>
      <nav
        aria-label={t('legal.navLabel')}
        className="flex flex-wrap items-center gap-x-4 gap-y-1 text-xs text-muted-foreground"
      >
        {enabled.map((page) => (
          <a
            key={page.slug}
            href={`${runtime.API_BASE_URL}/legal/${page.slug}`}
            target="_blank"
            rel="noopener noreferrer"
            className="inline-flex min-h-8 items-center underline-offset-4 hover:text-foreground hover:underline focus-visible:rounded-xs focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2"
          >
            {t(page.label)}
          </a>
        ))}
      </nav>
    </footer>
  )
}
