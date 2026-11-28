import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { ApiError, messageFor } from '@/api/errors'
import { ColorSwatchPicker } from '@/components/kit/ColorSwatchPicker'
import { ErrorText } from '@/components/kit/ErrorText'
import { Button } from '@/components/ui/button'
import { Dialog, DialogContent, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { useSaveCampaign, type Campaign, type CampaignPatch } from './queries'

/** Creates a campaign or edits one; an edit sends only what changed. */
export function CampaignDialog({ campaign, onClose }: { campaign?: Campaign; onClose: () => void }) {
  const { t } = useTranslation(['campaigns', 'common'])
  const save = useSaveCampaign()
  const [name, setName] = useState(campaign?.name ?? '')
  const [starts, setStarts] = useState(campaign?.starts_on ?? '')
  const [ends, setEnds] = useState(campaign?.ends_on ?? '')
  const [color, setColor] = useState<string | null>(campaign?.color ?? null)

  const endsInvalid = save.error instanceof ApiError && save.error.field === 'ends_on'

  const submit = () => {
    const base = { name: name.trim(), starts_on: starts || null, ends_on: ends || null, color }
    if (!campaign) {
      save.mutate({ body: base }, { onSuccess: onClose })
      return
    }
    const patch: CampaignPatch = {}
    if (base.name !== campaign.name) patch.name = base.name
    if (base.starts_on !== (campaign.starts_on ?? null)) patch.starts_on = base.starts_on
    if (base.ends_on !== (campaign.ends_on ?? null)) patch.ends_on = base.ends_on
    if (base.color !== (campaign.color ?? null)) patch.color = base.color
    if (Object.keys(patch).length === 0) {
      onClose()
      return
    }
    save.mutate({ id: campaign.id, body: patch }, { onSuccess: onClose })
  }

  return (
    <Dialog
      open
      onOpenChange={(o) => {
        if (!o) onClose()
      }}
    >
      <DialogContent>
        <DialogHeader>
          <DialogTitle>{campaign ? t('campaigns:dialog.editTitle') : t('campaigns:dialog.createTitle')}</DialogTitle>
        </DialogHeader>
        <div className="flex flex-col gap-1.5">
          <Label htmlFor="campaign-name">{t('campaigns:dialog.name')}</Label>
          <Input
            id="campaign-name"
            dir="auto"
            maxLength={100}
            value={name}
            onChange={(e) => {
              setName(e.target.value)
            }}
          />
        </div>
        <div className="grid grid-cols-2 gap-3">
          <div className="flex flex-col gap-1.5">
            <Label htmlFor="campaign-starts">{t('campaigns:dialog.starts')}</Label>
            <Input
              id="campaign-starts"
              type="date"
              dir="ltr"
              value={starts}
              onChange={(e) => {
                setStarts(e.target.value)
              }}
            />
          </div>
          <div className="flex flex-col gap-1.5">
            <Label htmlFor="campaign-ends">{t('campaigns:dialog.ends')}</Label>
            <Input
              id="campaign-ends"
              type="date"
              dir="ltr"
              value={ends}
              aria-invalid={endsInvalid}
              aria-describedby={endsInvalid ? 'campaign-ends-error' : undefined}
              onChange={(e) => {
                setEnds(e.target.value)
              }}
            />
            {endsInvalid && (
              <p id="campaign-ends-error" role="alert" className="text-sm text-destructive">
                {t('campaigns:endBeforeStart')}
              </p>
            )}
          </div>
        </div>
        <div className="flex flex-col gap-1.5">
          <Label>{t('campaigns:dialog.color')}</Label>
          <ColorSwatchPicker label={t('campaigns:dialog.color')} value={color} onChange={setColor} />
        </div>
        {!endsInvalid && <ErrorText error={save.error ? messageFor(save.error) : null} />}
        <DialogFooter>
          <Button variant="outline" onClick={onClose}>
            {t('common:actions.cancel')}
          </Button>
          <Button disabled={save.isPending || name.trim() === ''} onClick={submit}>
            {t('campaigns:dialog.save')}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
