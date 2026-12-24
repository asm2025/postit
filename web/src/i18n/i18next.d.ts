import 'i18next'
import type accounts from './en-US/accounts.json'
import type admin from './en-US/admin.json'
import type ai from './en-US/ai.json'
import type agents from './en-US/agents.json'
import type audit from './en-US/audit.json'
import type brand from './en-US/brand.json'
import type calendar from './en-US/calendar.json'
import type campaigns from './en-US/campaigns.json'
import type common from './en-US/common.json'
import type compose from './en-US/compose.json'
import type contacts from './en-US/contacts.json'
import type delegations from './en-US/delegations.json'
import type dns from './en-US/dns.json'
import type email from './en-US/email.json'
import type home from './en-US/home.json'
import type jobs from './en-US/jobs.json'
import type me from './en-US/me.json'
import type media from './en-US/media.json'
import type notifications from './en-US/notifications.json'
import type publish from './en-US/publish.json'
import type queue from './en-US/queue.json'
import type setup from './en-US/setup.json'
import type users from './en-US/users.json'
import type violations from './en-US/violations.json'

declare module 'i18next' {
  interface CustomTypeOptions {
    defaultNS: 'common'
    resources: {
      common: typeof common
      me: typeof me
      home: typeof home
      users: typeof users
      audit: typeof audit
      jobs: typeof jobs
      violations: typeof violations
      agents: typeof agents
      notifications: typeof notifications
      delegations: typeof delegations
      accounts: typeof accounts
      admin: typeof admin
      media: typeof media
      compose: typeof compose
      publish: typeof publish
      queue: typeof queue
      brand: typeof brand
      calendar: typeof calendar
      campaigns: typeof campaigns
      contacts: typeof contacts
      ai: typeof ai
      dns: typeof dns
      email: typeof email
      setup: typeof setup
    }
  }
}
