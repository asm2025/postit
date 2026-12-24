import i18next from 'i18next'
import LanguageDetector from 'i18next-browser-languagedetector'
import { initReactI18next } from 'react-i18next'
import enAccounts from './en-US/accounts.json'
import enAi from './en-US/ai.json'
import enAdmin from './en-US/admin.json'
import enAgents from './en-US/agents.json'
import enAudit from './en-US/audit.json'
import enBrand from './en-US/brand.json'
import enCalendar from './en-US/calendar.json'
import enCampaigns from './en-US/campaigns.json'
import enCommon from './en-US/common.json'
import enCompose from './en-US/compose.json'
import enContacts from './en-US/contacts.json'
import enDelegations from './en-US/delegations.json'
import enDns from './en-US/dns.json'
import enEmail from './en-US/email.json'
import enHome from './en-US/home.json'
import enJobs from './en-US/jobs.json'
import enMe from './en-US/me.json'
import enMedia from './en-US/media.json'
import enNotifications from './en-US/notifications.json'
import enPublish from './en-US/publish.json'
import enQueue from './en-US/queue.json'
import enSetup from './en-US/setup.json'
import enUsers from './en-US/users.json'
import enViolations from './en-US/violations.json'
import { dirOf, SUPPORTED, toAppLocale, type AppLocale } from './locales'

export const defaultNS = 'common'

export function currentLocale(): AppLocale {
  return toAppLocale(i18next.language)
}

/** Sets `<html lang dir>`. Done in JS because the CSP forbids an inline script. */
export function applyDocumentLocale(l: AppLocale = currentLocale()): void {
  document.documentElement.lang = l
  document.documentElement.dir = dirOf(l)
}

/** Awaited before the first render, so a right-to-left visitor never sees a left-to-right flash. */
export async function initI18n(): Promise<void> {
  if (!i18next.isInitialized) {
    await i18next
      .use(LanguageDetector)
      .use(initReactI18next)
      .init({
        resources: {
          'en-US': {
            common: enCommon,
            me: enMe,
            home: enHome,
            users: enUsers,
            audit: enAudit,
            jobs: enJobs,
            violations: enViolations,
            agents: enAgents,
            notifications: enNotifications,
            delegations: enDelegations,
            accounts: enAccounts,
            admin: enAdmin,
            media: enMedia,
            compose: enCompose,
            publish: enPublish,
            queue: enQueue,
            brand: enBrand,
            calendar: enCalendar,
            campaigns: enCampaigns,
            contacts: enContacts,
            ai: enAi,
            dns: enDns,
            email: enEmail,
            setup: enSetup,
          },
        },
        defaultNS,
        ns: [
          defaultNS,
          'me',
          'home',
          'users',
          'audit',
          'jobs',
          'violations',
          'agents',
          'notifications',
          'delegations',
          'accounts',
          'admin',
          'media',
          'compose',
          'publish',
          'queue',
          'brand',
          'calendar',
          'campaigns',
          'contacts',
          'ai',
          'dns',
          'email',
          'setup',
        ],
        fallbackLng: 'en-US',
        supportedLngs: [...SUPPORTED],
        nonExplicitSupportedLngs: false,
        load: 'currentOnly',
        interpolation: { escapeValue: false },
        detection: { order: ['localStorage', 'navigator'], caches: ['localStorage'] },
      })
  }
  applyDocumentLocale()
}

export async function setLocale(l: AppLocale): Promise<void> {
  await i18next.changeLanguage(l)
  applyDocumentLocale(l)
}

const UNSAVED_KEY = 'postit.localeUnsaved'

/** Whether the language was picked while signed out and still has to be saved to the account. */
export function localeUnsaved(): boolean {
  try {
    return localStorage.getItem(UNSAVED_KEY) === '1'
  } catch {
    return false
  }
}

export function setLocaleUnsaved(unsaved: boolean): void {
  try {
    if (unsaved) localStorage.setItem(UNSAVED_KEY, '1')
    else localStorage.removeItem(UNSAVED_KEY)
  } catch {
    // Storage blocked: the account keeps its saved language.
  }
}
