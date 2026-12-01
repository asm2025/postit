import type { Params } from 'react-router'
import { sectionCrumb } from '@/components/shell/crumbs'
import { nameCrumb, TrailView, useCrumbT } from '@/components/shell/TrailBar'
import { postHeadline } from './postHeadline'
import { usePostCached } from './queries'

/** Compose > the post's first line, or "New post" for a post not made yet. */
export function PostTrail({ params }: { params: Params }) {
  const t = useCrumbT()
  const isNew = params.postId === 'new'
  const post = usePostCached(isNew ? null : (params.postId ?? null))
  const compose = sectionCrumb(t, 'compose')
  if (isNew) return <TrailView items={[compose, { label: t('compose:crumb.newPost') }]} />
  if (post.isError) return <TrailView items={[compose]} />
  return (
    <TrailView
      items={[
        compose,
        post.data
          ? nameCrumb(postHeadline(post.data.post.text, t('compose:drafts.noText')))
          : { label: t('compose:crumb.post') },
      ]}
    />
  )
}
