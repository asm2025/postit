import { useId, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Link, useLocation, useNavigate, useParams } from 'react-router'
import { ApiError, messageFor } from '@/api/errors'
import { ConfirmDialog } from '@/components/ConfirmDialog'
import { DangerZone } from '@/components/kit/DangerZone'
import { EmptyState } from '@/components/kit/EmptyState'
import { ErrorText } from '@/components/kit/ErrorText'
import { FactList } from '@/components/kit/FactList'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { PageHeader } from '@/components/kit/PageHeader'
import { SecretInput } from '@/components/kit/SecretInput'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { isolate } from '@/i18n/bidi'
import { aiErrorText, failureText } from './failures'
import { ModelList } from './ModelList'
import { isOtherModel, modelOptions } from './models'
import { ProblemList } from './ProblemList'
import { cleanKey, type JustAdded } from './providerForm'
import {
  presetName,
  useAiModels,
  useAiPresets,
  useAiProvider,
  useDeleteProvider,
  useTestProvider,
  useUpdateProvider,
  type AiOwnerProvider,
  type AiTestResult,
} from './queries'

/** One provider, for its owner: its facts, a connection test, and everything that can change. */
export function ProviderPage() {
  const { t } = useTranslation(['ai', 'common'])
  const { id = '' } = useParams()
  const provider = useAiProvider(id)
  if (provider.isPending) return <p className="text-muted-foreground">{t('common:loading')}</p>
  if (provider.isError || provider.data.view !== 'owner') {
    const notFound = provider.isError && provider.error instanceof ApiError && provider.error.status === 404
    return (
      <div className="flex flex-col items-start gap-3">
        <EmptyState>
          {notFound || !provider.isError ? t('ai:provider.notFound') : messageFor(provider.error)}
        </EmptyState>
        <Button asChild variant="outline">
          <Link to="/ai">{t('ai:provider.back')}</Link>
        </Button>
      </div>
    )
  }
  return <Detail provider={provider.data} />
}

function TestResultLine({ result }: { result: AiTestResult }) {
  const { t } = useTranslation('ai')
  if (result.ok) {
    return (
      <p role="status" className="text-sm">
        {result.models_found != null
          ? t('provider.testOkModels', { count: result.models_found })
          : t('provider.testOk')}
      </p>
    )
  }
  return (
    <p role="status" className="text-sm text-destructive">
      {result.reason ? failureText(result.reason, {}) : t('provider.testFailed')}
    </p>
  )
}

function Detail({ provider }: { provider: AiOwnerProvider }) {
  const { t } = useTranslation(['ai', 'common'])
  const navigate = useNavigate()
  const location = useLocation()
  const presets = useAiPresets()
  const tester = useTestProvider()
  const remove = useDeleteProvider()
  // Separate instances, so the one that carries an API key can be dropped on its own.
  const rename = useUpdateProvider(provider.id)
  const keyChange = useUpdateProvider(provider.id)
  const setup = useUpdateProvider(provider.id)
  const [showAll, setShowAll] = useState(false)
  const live = useAiModels(provider.id, { enabled: showAll })
  const [name, setName] = useState(provider.name)
  const [newKey, setNewKey] = useState('')
  const [keyDone, setKeyDone] = useState(false)
  const [confirming, setConfirming] = useState(false)
  const nameId = useId()
  const keyId = useId()

  const first = (location.state as JustAdded | null)?.test ?? null
  const result = tester.data ?? (tester.isIdle ? first : null)
  const models = live.data?.models ?? provider.models
  const chosen = provider.default_model ?? ''

  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader eyebrow={t('ai:title')} title={<bdi dir="auto">{provider.name}</bdi>} />
      <FactList
        facts={[
          [t('ai:provider.fact.preset'), <bdi dir="auto">{presetName(provider, presets.data)}</bdi>],
          [t('ai:provider.fact.protocol'), <bdi dir="ltr">{provider.protocol}</bdi>],
          [
            t('ai:provider.fact.baseUrl'),
            provider.base_url ? <bdi dir="ltr">{provider.base_url}</bdi> : t('ai:provider.none'),
          ],
          [t('ai:provider.fact.key'), provider.has_key ? t('ai:provider.keySet') : t('ai:provider.keyNone')],
          [
            t('ai:provider.fact.headers'),
            provider.header_names.length > 0 ? (
              <bdi dir="ltr">{provider.header_names.join(', ')}</bdi>
            ) : (
              t('ai:provider.none')
            ),
          ],
        ]}
      />

      <section className="flex max-w-lg flex-col gap-3">
        <div className="flex flex-wrap items-center gap-3">
          <Button
            variant="outline"
            disabled={tester.isPending}
            onClick={() => {
              tester.mutate(provider.id)
            }}
          >
            {tester.isPending ? t('ai:provider.testing') : t('ai:provider.test')}
          </Button>
          {provider.is_default ? (
            <Badge variant="secondary">{t('ai:provider.isDefault')}</Badge>
          ) : (
            <Button
              variant="outline"
              disabled={setup.isPending}
              onClick={() => {
                setup.mutate({ make_default: true })
              }}
            >
              {t('ai:provider.makeDefault')}
            </Button>
          )}
        </div>
        {result && <TestResultLine result={result} />}
        {tester.error ? <ErrorText error={aiErrorText(tester.error)} /> : null}
      </section>

      <section className="flex max-w-lg flex-col gap-4">
        <div className="flex flex-col gap-1.5">
          <label htmlFor={nameId} className="text-sm font-medium">
            {t('ai:provider.name')}
          </label>
          <div className="flex gap-2">
            <Input
              id={nameId}
              dir="auto"
              maxLength={100}
              value={name}
              onChange={(e) => {
                setName(e.target.value)
              }}
            />
            <Button
              variant="outline"
              disabled={rename.isPending || name.trim() === '' || name.trim() === provider.name}
              onClick={() => {
                rename.mutate({ name: name.trim() })
              }}
            >
              {t('ai:provider.rename')}
            </Button>
          </div>
          <ProblemList error={rename.error} />
        </div>

        <form
          className="flex flex-col gap-1.5"
          onSubmit={(e) => {
            e.preventDefault()
            const cleaned = cleanKey(newKey)
            if (!cleaned) return
            setKeyDone(false)
            keyChange.mutate(
              { api_key: cleaned },
              {
                onSuccess: () => {
                  setNewKey('')
                  setKeyDone(true)
                  keyChange.reset()
                },
              },
            )
          }}
        >
          <label htmlFor={keyId} className="text-sm font-medium">
            {t('ai:provider.replaceKey')}
          </label>
          <div className="flex items-start gap-2">
            <div className="flex-1">
              <SecretInput
                id={keyId}
                value={newKey}
                onChange={(v) => {
                  setNewKey(v)
                  setKeyDone(false)
                }}
                disabled={keyChange.isPending}
              />
            </div>
            <Button type="submit" variant="outline" disabled={keyChange.isPending || cleanKey(newKey) === ''}>
              {t('ai:provider.saveKey')}
            </Button>
          </div>
          {keyDone && (
            <p role="status" className="text-sm text-muted-foreground">
              {t('ai:provider.keyReplaced')}
            </p>
          )}
          <ProblemList error={keyChange.error} />
        </form>

        <div className="flex flex-col gap-1.5">
          <span className="text-sm font-medium">{t('ai:defaultModel.label')}</span>
          <OptionSelect
            aria-label={t('ai:defaultModel.label')}
            value={chosen}
            options={modelOptions(models)}
            disabled={setup.isPending || models.length === 0}
            onChange={(v) => {
              if (v !== '') setup.mutate({ default_model: v })
            }}
          />
          {chosen !== '' && isOtherModel(models, chosen) && (
            <p role="status" className="text-sm text-muted-foreground">
              {t('ai:models.otherWarning')}
            </p>
          )}
          <ProblemList error={setup.error} />
        </div>
      </section>

      <section aria-labelledby="models-title" className="flex max-w-lg flex-col gap-3">
        <h2 id="models-title" className="font-display text-xl font-semibold">
          {t('ai:provider.modelsTitle')}
        </h2>
        {live.data ? (
          <ModelList list={live.data} />
        ) : (
          <>
            <ModelList list={{ models: provider.models }} />
            <Button
              variant="outline"
              className="self-start"
              disabled={live.isFetching}
              onClick={() => {
                setShowAll(true)
              }}
            >
              {live.isFetching ? t('ai:provider.loadingModels') : t('ai:provider.showModels')}
            </Button>
            {live.error ? <ErrorText error={aiErrorText(live.error)} /> : null}
          </>
        )}
      </section>

      <DangerZone pinned description={t('ai:provider.deleteDescription')}>
        <Button
          variant="destructive"
          onClick={() => {
            setConfirming(true)
          }}
        >
          {t('common:actions.delete')}
        </Button>
      </DangerZone>
      <ConfirmDialog
        open={confirming}
        title={t('ai:provider.deleteTitle')}
        description={t('ai:provider.deleteDescription')}
        confirmLabel={t('ai:provider.deleteConfirm', { name: isolate(provider.name) })}
        destructive
        busy={remove.isPending}
        onCancel={() => {
          setConfirming(false)
        }}
        onConfirm={() => {
          remove.mutate(provider.id, {
            onSuccess: () => {
              setConfirming(false)
              void navigate('/ai')
            },
          })
        }}
      />
      <ErrorText error={remove.error ? messageFor(remove.error) : null} />
    </div>
  )
}
