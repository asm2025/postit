import { ChevronRight } from 'lucide-react'
import { Fragment, type ReactNode } from 'react'
import { Link } from 'react-router'
import {
  Breadcrumb,
  BreadcrumbItem,
  BreadcrumbLink,
  BreadcrumbList,
  BreadcrumbPage,
  BreadcrumbSeparator,
} from '@/components/ui/breadcrumb'

export interface Crumb {
  /** Text, or a node for user text the caller wrapped in `<bdi dir="auto">`. */
  label: ReactNode
  /** Where the crumb leads. The last item is the current page and has none. */
  to?: string
  /** The full text for the tooltip when `label` is a node; a string label is its own title. */
  title?: string
}

/**
 * The trail under the header: the parents of the current page, then the page itself. The last item
 * is not a link. Nothing in a trail is more than three deep today, so there is no collapsed form.
 */
export function Breadcrumbs({ label, items }: { label: string; items: Crumb[] }) {
  return (
    <Breadcrumb aria-label={label}>
      <BreadcrumbList>
        {items.map((item, i) => {
          const last = i === items.length - 1
          // The last item is the current page; one that names a place is a parent standing in for a page that has no name.
          const page = last && item.to === undefined
          return (
            <Fragment key={i}>
              <BreadcrumbItem>
                {page ? (
                  // A long name is cut with an ellipsis, and its full text stays in the title.
                  <BreadcrumbPage
                    className="truncate"
                    title={item.title ?? (typeof item.label === 'string' ? item.label : undefined)}
                  >
                    {item.label}
                  </BreadcrumbPage>
                ) : (
                  <BreadcrumbLink asChild>
                    <Link to={item.to ?? '/'}>{item.label}</Link>
                  </BreadcrumbLink>
                )}
              </BreadcrumbItem>
              {!last && (
                <BreadcrumbSeparator>
                  <ChevronRight className="rtl:rotate-180" />
                </BreadcrumbSeparator>
              )}
            </Fragment>
          )
        })}
      </BreadcrumbList>
    </Breadcrumb>
  )
}
