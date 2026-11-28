import { useMemo } from 'react'
import { useTranslation } from 'react-i18next'
import { Link } from 'react-router'
import { DataTable } from '@/components/kit/DataTable'
import { ErrorText } from '@/components/kit/ErrorText'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { PageHeader } from '@/components/kit/PageHeader'
import { columnHelper } from '@/components/kit/tableColumns'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { useCampaigns } from '@/features/campaigns/queries'
import { useFormat } from '@/i18n/useFormat'
import { useListParams } from '@/lib/listParams'
import { useAccess } from '@/workspace/useAccess'
import { usePosts, type PostStatus, type PostSummary } from './queries'

const STATUSES: PostStatus[] = ['draft', 'scheduled', 'publishing', 'published', 'partial', 'failed', 'canceled']

/** The workspace's posts, so a saved draft can be found again. Drafts by default. */
export function DraftsPage() {
  const { t } = useTranslation(['compose', 'common'])
  const { relative } = useFormat()
  const canEdit = useAccess().atLeast('edit')
  const list = useListParams()
  const status = list.get('status') || 'draft'
  const posts = usePosts({
    status: status === 'all' ? undefined : (status as PostStatus),
    page: list.page,
    pageSize: list.pageSize,
  })
  const campaigns = useCampaigns({ includeArchived: true, page: 1, pageSize: 100 })
  const campaignNames = useMemo(
    () => new Map((campaigns.data?.data ?? []).map((c) => [c.id, c.name])),
    [campaigns.data],
  )

  const columns = useMemo(() => {
    const col = columnHelper<PostSummary>()
    return col.columns([
      col.display({
        id: 'post',
        header: t('compose:drafts.col.post'),
        meta: { className: 'max-w-md whitespace-normal' },
        cell: ({ row: { original: p } }) => {
          const head = p.text.split('\n')[0] ?? ''
          return (
            <Link to={`/compose/${p.id}`} className="block truncate font-medium underline">
              <bdi dir="auto">{head === '' ? t('compose:drafts.noText') : head}</bdi>
            </Link>
          )
        },
      }),
      col.display({
        id: 'status',
        header: t('compose:drafts.col.status'),
        cell: ({ row: { original: p } }) => <Badge variant="outline">{t(`compose:status.${p.status}`)}</Badge>,
      }),
      col.display({
        id: 'campaign',
        header: t('compose:drafts.col.campaign'),
        cell: ({ row: { original: p } }) =>
          p.campaign_id ? <bdi dir="auto">{campaignNames.get(p.campaign_id) ?? '…'}</bdi> : null,
      }),
      col.display({
        id: 'updated',
        header: t('compose:drafts.col.updated'),
        cell: ({ row: { original: p } }) => relative(p.updated_at),
      }),
    ])
  }, [t, relative, campaignNames])

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={t('compose:drafts.title')}>
        <div className="flex flex-wrap items-center gap-3">
          {canEdit && (
            <Button asChild>
              <Link to="/compose/new">{t('compose:drafts.new')}</Link>
            </Button>
          )}
          <div className="ms-auto flex items-center gap-2 text-sm">
            <span>{t('compose:drafts.filter')}</span>
            <OptionSelect
              aria-label={t('compose:drafts.filter')}
              value={status}
              options={[
                { value: 'all', label: t('compose:status.all') },
                ...STATUSES.map((s) => ({ value: s, label: t(`compose:status.${s}`) })),
              ]}
              onChange={(v) => {
                list.set({ status: v === 'draft' ? undefined : v })
              }}
            />
          </div>
        </div>
      </PageHeader>
      {posts.isError && <ErrorText error={posts.error} />}
      <DataTable
        columns={columns}
        data={posts.data?.data}
        getRowId={(p) => p.id}
        label={t('compose:drafts.title')}
        empty={<p className="text-sm text-muted-foreground">{t('compose:drafts.empty')}</p>}
        pagination={posts.data ? list.paging(posts.data.total) : undefined}
      />
    </div>
  )
}
