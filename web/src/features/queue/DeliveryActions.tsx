import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { ApiError, messageFor } from '@/api/errors'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { ErrorText } from '@/components/kit/ErrorText'
import { Button } from '@/components/ui/button'
import { Checkbox } from '@/components/ui/checkbox'
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog'
import { useAccess } from '@/workspace/useAccess'
import { actionsFor, cancelSummary, type Delivery } from './deliveryStates'
import { useCancelDelivery, useResolveDelivery, useRetryDelivery } from './jobQueries'

/**
 * What can be done to one delivery in its state: cancel it, send it again (with a tick, and a second one when it may
 * already be live), or say by hand what happened to it. Needs `publish` and the account inside the grant's limit.
 */
export function DeliveryActions({
  delivery,
  deliveries,
}: {
  delivery: Delivery
  /** Every delivery of the job, so a cancel report can say why one could not be canceled. */
  deliveries: readonly Delivery[]
}) {
  const { t } = useTranslation(['queue', 'common'])
  const access = useAccess()
  const actions = actionsFor(delivery)
  const cancel = useCancelDelivery()
  const retry = useRetryDelivery()
  const resolve = useResolveDelivery()
  const [dialog, setDialog] = useState<'cancel' | 'retry' | 'resolve' | null>(null)
  const [confirmed, setConfirmed] = useState(false)
  const [acknowledged, setAcknowledged] = useState(false)
  const [askAck, setAskAck] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  const [lines, setLines] = useState<string[]>([])

  if (!access.atLeast('publish') || !access.inLimit(delivery.account_id)) return null
  if (!actions.cancel && !actions.retry && !actions.resolve) return null

  const needsAck = actions.acknowledgeUnknown || askAck
  const close = () => {
    setDialog(null)
    setConfirmed(false)
    setAcknowledged(false)
    setAskAck(false)
    setProblem(null)
  }
  const fail = (e: unknown) => {
    if (e instanceof ApiError && e.code === 'acknowledgment_required') {
      setAskAck(true)
      setAcknowledged(false)
    }
    if (e instanceof ApiError && e.code === 'confirmation_required') setConfirmed(false)
    setProblem(messageFor(e))
  }

  return (
    <div className="flex flex-col gap-2">
      <div className="flex flex-wrap gap-2">
        {actions.cancel && (
          <Button
            size="sm"
            variant="outline"
            onClick={() => {
              setProblem(null)
              setDialog('cancel')
            }}
          >
            {t('actions.cancel')}
          </Button>
        )}
        {actions.retry && (
          <Button
            size="sm"
            variant="outline"
            onClick={() => {
              setProblem(null)
              setDialog('retry')
            }}
          >
            {t('actions.retry')}
          </Button>
        )}
        {actions.resolve && (
          <Button
            size="sm"
            variant="outline"
            onClick={() => {
              setProblem(null)
              setDialog('resolve')
            }}
          >
            {t('actions.resolve')}
          </Button>
        )}
      </div>
      {lines.length > 0 && (
        <ul role="status" className="text-xs text-muted-foreground">
          {lines.map((line) => (
            <li key={line}>{line}</li>
          ))}
        </ul>
      )}
      {!dialog && problem && <ErrorText error={problem} />}

      <ConfirmDialog
        open={dialog === 'cancel'}
        title={t('cancel.delivery.title')}
        description={
          delivery.state === 'in_flight'
            ? t('cancel.delivery.bodyInFlight')
            : delivery.operation === 'direct' && delivery.state === 'processing'
              ? `${t('cancel.delivery.body')} ${t('cancel.delivery.bodyDirect')}`
              : t('cancel.delivery.body')
        }
        confirmLabel={t('cancel.delivery.button')}
        destructive
        busy={cancel.isPending}
        onCancel={close}
        onConfirm={() => {
          cancel.mutate(delivery.id, {
            onSuccess: (report) => {
              setLines(cancelSummary(report, deliveries))
              close()
            },
            onError: (e) => {
              close()
              setProblem(messageFor(e))
            },
          })
        }}
      />

      <Dialog
        open={dialog === 'retry'}
        onOpenChange={(o) => {
          if (!o) close()
        }}
      >
        <DialogContent>
          <DialogHeader>
            <DialogTitle>{t('retry.title')}</DialogTitle>
            <DialogDescription>{t('retry.body')}</DialogDescription>
          </DialogHeader>
          <label className="flex items-start gap-2 text-sm">
            <Checkbox
              className="mt-0.5"
              checked={confirmed}
              onCheckedChange={(on) => {
                setConfirmed(on === true)
              }}
            />
            {t('retry.confirm')}
          </label>
          {needsAck && (
            <label className="flex items-start gap-2 text-sm">
              <Checkbox
                className="mt-0.5"
                checked={acknowledged}
                onCheckedChange={(on) => {
                  setAcknowledged(on === true)
                }}
              />
              {t('retry.acknowledge')}
            </label>
          )}
          <ErrorText error={problem} />
          <DialogFooter>
            <Button variant="outline" onClick={close}>
              {t('common:actions.cancel')}
            </Button>
            <Button
              disabled={!confirmed || (needsAck && !acknowledged) || retry.isPending}
              onClick={() => {
                retry.mutate(
                  { id: delivery.id, acknowledge: needsAck && acknowledged },
                  {
                    onSuccess: close,
                    onError: fail,
                  },
                )
              }}
            >
              {t('retry.button')}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Dialog
        open={dialog === 'resolve'}
        onOpenChange={(o) => {
          if (!o) close()
        }}
      >
        <DialogContent>
          <DialogHeader>
            <DialogTitle>{t('resolve.title')}</DialogTitle>
            <DialogDescription>{t('resolve.body')}</DialogDescription>
          </DialogHeader>
          <ErrorText error={problem} />
          <DialogFooter>
            {(['published', 'failed'] as const).map((outcome) => (
              <Button
                key={outcome}
                variant={outcome === 'published' ? 'default' : 'outline'}
                disabled={resolve.isPending}
                onClick={() => {
                  resolve.mutate(
                    { id: delivery.id, outcome },
                    {
                      onSuccess: close,
                      onError: fail,
                    },
                  )
                }}
              >
                {t(`resolve.${outcome}`)}
              </Button>
            ))}
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  )
}
