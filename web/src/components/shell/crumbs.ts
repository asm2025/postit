import type { ParseKeys, TFunction } from 'i18next'
import type { ComponentType } from 'react'
import type { Params, UIMatch } from 'react-router'
import type { Crumb } from '@/components/kit/Breadcrumbs'

/** The namespaces a crumb label can name; a trail loads all of them. */
export const CRUMB_NAMESPACES = ['common', 'accounts', 'ai', 'compose', 'contacts', 'jobs', 'queue', 'setup'] as const
export type CrumbNamespace = (typeof CRUMB_NAMESPACES)[number]
/** An i18n key a static crumb names, `shell.accounts` or `accounts:crumb.import`. */
export type CrumbKey = ParseKeys<readonly ['common', 'accounts', 'ai', 'compose', 'contacts', 'jobs', 'queue', 'setup']>
export type CrumbT = TFunction<readonly ['common', 'accounts', 'ai', 'compose', 'contacts', 'jobs', 'queue', 'setup']>

/** One crumb of a static trail: `label` is an i18n key, `to` is absent on the current page. */
export interface TrailItem {
  label: CrumbKey
  to?: string
}

/**
 * The sections a trail starts at. Each reuses the sidebar's or the account menu's label, so a section
 * reads the same in the trail and in the navigation.
 */
export const SECTIONS = {
  accounts: { label: 'shell.accounts', to: '/accounts' },
  compose: { label: 'shell.compose', to: '/compose' },
  queue: { label: 'shell.queue', to: '/queue' },
  history: { label: 'shell.history', to: '/history' },
  ai: { label: 'shell.ai', to: '/ai' },
  jobs: { label: 'shell.jobs', to: '/jobs' },
  contacts: { label: 'shell.contacts', to: '/contacts' },
} as const satisfies Record<string, TrailItem & { to: string }>
export type Section = keyof typeof SECTIONS

/** A section as a translated crumb that leads to it. */
export function sectionCrumb(t: CrumbT, section: Section): Crumb {
  const { label, to } = SECTIONS[section]
  return { label: t(label), to }
}

/** What a route's `handle` carries for the breadcrumb trail: a fixed list, or a component that reads its page's data. */
export type TrailHandle =
  { trail: readonly TrailItem[] } | { Trail: ComponentType<{ params: Params }>; trail?: undefined }

export type ResolvedTrail =
  | { kind: 'static'; items: readonly TrailItem[] }
  | { kind: 'data'; Trail: ComponentType<{ params: Params }>; params: Params }

function handleOf(match: UIMatch): TrailHandle | null {
  const handle = match.handle as Partial<TrailHandle> | undefined
  if (handle && typeof handle === 'object' && ('trail' in handle || 'Trail' in handle)) return handle as TrailHandle
  return null
}

/**
 * The trail of the deepest match that has one, or null on a top-level page. A data trail gets the
 * params of the match it came from, so it reads the page it belongs to.
 */
export function trailOf(matches: readonly UIMatch[]): ResolvedTrail | null {
  for (let i = matches.length - 1; i >= 0; i -= 1) {
    const match = matches[i]
    const handle = handleOf(match)
    if (!handle) continue
    if (handle.trail) return { kind: 'static', items: handle.trail }
    if ('Trail' in handle) return { kind: 'data', Trail: handle.Trail, params: match.params }
  }
  return null
}
