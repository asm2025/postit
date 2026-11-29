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
import { failureText } from './failures'
import { ModelList } from './ModelList'
import { isOtherModel, modelOptions } from './models'
import { ProblemList } from './ProblemList'
import { AiErrorText, ProviderSaid } from './ProviderSaid'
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
    <div className="flex flex-col gap-1">
      <p role="status" className="text-sm text-destructive">
        {result.reason ? failureText(result.reason, {}) : t('provider.testFailed')}
      </p>
      <ProviderSaid message={result.provider_message} />
    </div>
  )
}

/** The picker's value for "type a model ID"; a real model ID never starts with a space. */
const ANOTHER_MODEL = ' another'

const LOOPBACK = new Set(['localhost', '127.0.0.1', '[::1]'])

/**
 * The same address on `host.docker.internal`, when it names this machine: inside the postit
 * container, `localhost` is the container itself.
 */
function dockerAddress(baseUrl: string | null | undefined): string | null {
  if (!baseUrl) return null
  try {
    const url = new URL(baseUrl)
    if (!LOOPBACK.has(url.hostname)) return null
    url.hostname = 'host.docker.internal'
    return url.toString()
  } catch {
    return null
  }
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
  const move = useUpdateProvider(provider.id)
  const [showAll, setShowAll] = useState(false)
  const live = useAiModels(provider.id, { enabled: showAll })
  const [name, setName] = useState(provider.name)
  const [address, setAddress] = useState(provider.base_url ?? '')
  // Set once the address changes: the test from when the provider was added no longer applies.
  const [moved, setMoved] = useState(false)
  const [newKey, setNewKey] = useState('')
  const [keyDone, setKeyDone] = useState(false)
  const [typing, setTyping] = useState(false)
  const [typed, setTyped] = useState('')
  const [confirming, setConfirming] = useState(false)
  const nameId = useId()
  const addressId = useId()
  const keyId = useId()
  const modelId = useId()

  const first = (location.state as JustAdded | null)?.test ?? null
  const result = tester.data ?? (tester.isIdle && !moved ? first : null)
  const models = live.data?.models ?? provider.models
  const chosen = provider.default_model ?? ''
  // With no known models (a local server postit cannot reach yet), the model is typed.
  const known = models.length > 0
  const local = presets.data?.find((p) => p.key === provider.preset)?.local ?? false
  const dockerHint = local ? dockerAddress(provider.base_url) : null
  const newAddress = address.trim()

  // A test from before the address changed says nothing about the new one, so the new address
  // is tested at once.
  const saveAddress = (url: string) => {
    move.mutate(
      { base_url: url },
      {
        onSuccess: () => {
          setAddress(url)
          setMoved(true)
          tester.reset()
          tester.mutate(provider.id)
        },
      },
    )
  }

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
        <AiErrorText error={tester.error} />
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
          <ProblemList error={rename.error} title={t('ai:provider.problems')} />
        </div>

        <form
          className="flex flex-col gap-1.5"
          onSubmit={(e) => {
            e.preventDefault()
            if (newAddress !== '') saveAddress(newAddress)
          }}
        >
          <label htmlFor={addressId} className="text-sm font-medium">
            {t('ai:provider.address')}
          </label>
          <div className="flex gap-2">
            <Input
              id={addressId}
              type="url"
              dir="ltr"
              value={address}
              onChange={(e) => {
                setAddress(e.target.value)
              }}
            />
            <Button
              type="submit"
              variant="outline"
              disabled={move.isPending || newAddress === '' || newAddress === provider.base_url}
            >
              {t('ai:provider.saveAddress')}
            </Button>
          </div>
          {dockerHint && (
            <p className="text-xs text-muted-foreground">
              {t('ai:provider.dockerHint')}{' '}
              <code dir="ltr" className="rounded bg-muted px-1">
                {dockerHint}
              </code>{' '}
              <Button
                type="button"
                variant="link"
                size="sm"
                className="h-auto p-0 text-xs"
                disabled={move.isPending}
                onClick={() => {
                  saveAddress(dockerHint)
                }}
              >
                {t('ai:provider.useAddress')}
              </Button>
            </p>
          )}
          <ProblemList error={move.error} title={t('ai:provider.problems')} />
        </form>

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
          <ProblemList error={keyChange.error} title={t('ai:provider.problems')} />
        </form>

        <div className="flex flex-col gap-1.5">
          <span className="text-sm font-medium">{t('ai:defaultModel.label')}</span>
          {known && (
            <OptionSelect
              aria-label={t('ai:defaultModel.label')}
              value={typing ? ANOTHER_MODEL : chosen}
              anyLabel={t('ai:defaultModel.none')}
              options={[...modelOptions(models), { value: ANOTHER_MODEL, label: t('ai:defaultModel.another') }]}
              disabled={setup.isPending}
              onChange={(v) => {
                setTyping(v === ANOTHER_MODEL)
                if (v === ANOTHER_MODEL || v === chosen) return
                // An empty choice clears the default: each request then names its model.
                setup.mutate({ default_model: v === '' ? null : v })
              }}
            />
          )}
          <p className="text-xs text-muted-foreground">{t('ai:defaultModel.help')}</p>
          {(!known || typing) && (
            <form
              className="flex flex-col gap-1.5"
              onSubmit={(e) => {
                e.preventDefault()
                const id = typed.trim()
                if (id === '') return
                setup.mutate(
                  { default_model: id },
                  {
                    onSuccess: () => {
                      setTyped('')
                      setTyping(false)
                    },
                  },
                )
              }}
            >
              <label htmlFor={modelId} className="text-xs text-muted-foreground">
                {t('ai:defaultModel.id')}
              </label>
              <div className="flex gap-2">
                <Input
                  id={modelId}
                  dir="ltr"
                  value={typed}
                  disabled={setup.isPending}
                  onChange={(e) => {
                    setTyped(e.target.value)
                  }}
                />
                <Button type="submit" variant="outline" disabled={setup.isPending || typed.trim() === ''}>
                  {t('ai:defaultModel.save')}
                </Button>
              </div>
              <p className="text-xs text-muted-foreground">{t('ai:defaultModel.idHelp')}</p>
            </form>
          )}
          {chosen !== '' && isOtherModel(models, chosen) && (
            <p role="status" className="text-sm text-muted-foreground">
              {t('ai:models.otherWarning')}
            </p>
          )}
          <ProblemList error={setup.error} title={t('ai:provider.problems')} />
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
            <AiErrorText error={live.error} />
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
