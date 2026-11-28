import { useEffect, useId, useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Link, useNavigate } from 'react-router'
import { EmptyState } from '@/components/kit/EmptyState'
import { PageHeader } from '@/components/kit/PageHeader'
import { SecretInput } from '@/components/kit/SecretInput'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { CustomProviderForm } from './CustomProviderForm'
import { PresetCard } from './PresetCard'
import { ProblemList } from './ProblemList'
import { cleanKey, type JustAdded } from './providerForm'
import { useAiPresets, useCreateProvider, useTestProvider, type AiPreset, type CreateProviderInput } from './queries'

type Choice = { kind: 'preset'; preset: AiPreset } | { kind: 'custom' } | null

/** Adds a provider from a preset or a pasted entry, tests it once, and opens it. */
export function AddProviderPage() {
  const { t } = useTranslation(['ai', 'common'])
  const presets = useAiPresets()
  const create = useCreateProvider()
  const test = useTestProvider()
  const navigate = useNavigate()
  const [choice, setChoice] = useState<Choice>(null)
  const mounted = useRef(true)
  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
    }
  }, [])

  // The test runs here, once, right after the provider exists; never from an effect, which
  // StrictMode would run twice against the per-user AI bucket.
  const submit = (body: CreateProviderInput, done: () => void) => {
    create.mutate(body, {
      onSuccess: (provider) => {
        // The key leaves the form and the mutation's variables before anything else happens.
        done()
        create.reset()
        void test
          .mutateAsync(provider.id)
          .catch(() => null)
          .then((result) => {
            // Someone who left while the test ran stays where they went.
            if (mounted.current) void navigate(`/ai/${provider.id}`, { state: { test: result } satisfies JustAdded })
          })
      },
    })
  }

  const hosted = presets.data?.filter((p) => !p.local) ?? []
  const local = presets.data?.filter((p) => p.local && p.available) ?? []
  const busy = create.isPending || test.isPending

  return (
    <div className="flex max-w-3xl flex-col gap-6">
      <PageHeader eyebrow={t('ai:title')} title={t('ai:add.title')}>
        <p className="text-sm text-muted-foreground">{t('ai:add.intro')}</p>
      </PageHeader>
      {choice === null ? (
        presets.isPending ? (
          <p className="text-muted-foreground">{t('common:loading')}</p>
        ) : (
          <div className="flex flex-col gap-6">
            <ul className="grid gap-3 sm:grid-cols-2" aria-label={t('ai:add.hosted')}>
              {hosted.map((p) => (
                <PresetCard
                  key={p.key}
                  preset={p}
                  onChoose={() => {
                    create.reset()
                    setChoice({ kind: 'preset', preset: p })
                  }}
                />
              ))}
            </ul>
            {local.length > 0 && (
              <section className="flex flex-col gap-2">
                <h2 className="text-base font-semibold">{t('ai:add.local')}</h2>
                <ul className="grid gap-3 sm:grid-cols-2">
                  {local.map((p) => (
                    <PresetCard
                      key={p.key}
                      preset={p}
                      onChoose={() => {
                        create.reset()
                        setChoice({ kind: 'preset', preset: p })
                      }}
                    />
                  ))}
                </ul>
              </section>
            )}
            <ul>
              <li className="flex flex-col gap-2 rounded-xl border p-4 sm:max-w-sm">
                <h3 className="text-base font-semibold">{t('ai:add.customCard')}</h3>
                <p className="text-sm text-muted-foreground">{t('ai:add.customHint')}</p>
                <Button
                  size="sm"
                  className="self-start"
                  onClick={() => {
                    create.reset()
                    setChoice({ kind: 'custom' })
                  }}
                >
                  {t('ai:add.choose', { name: t('ai:add.customCard') })}
                </Button>
              </li>
            </ul>
            {presets.isError && <EmptyState>{t('common:errors.generic')}</EmptyState>}
            <Button asChild variant="outline" className="self-start">
              <Link to="/ai">{t('ai:add.back')}</Link>
            </Button>
          </div>
        )
      ) : (
        <div className="flex flex-col gap-4">
          {choice.kind === 'preset' ? (
            <PresetForm
              preset={choice.preset}
              pending={busy}
              error={create.error}
              onSubmit={(body, done) => {
                submit(body, done)
              }}
            />
          ) : (
            <CustomProviderForm
              pending={busy}
              error={create.error}
              onSubmit={(body, clear) => {
                submit(body, clear)
              }}
            />
          )}
          <Button
            variant="ghost"
            className="self-start"
            onClick={() => {
              create.reset()
              setChoice(null)
            }}
          >
            {t('ai:add.another')}
          </Button>
        </div>
      )}
    </div>
  )
}

function PresetForm({
  preset,
  pending,
  error,
  onSubmit,
}: {
  preset: AiPreset
  pending: boolean
  error: unknown
  onSubmit: (body: CreateProviderInput, clearKey: () => void) => void
}) {
  const { t } = useTranslation('ai')
  const keyId = useId()
  const modelId = useId()
  // The key lives here and nowhere else: sent once, cleared on success.
  const [key, setKey] = useState('')
  const [model, setModel] = useState('')
  return (
    <form
      className="flex max-w-lg flex-col gap-4"
      onSubmit={(e) => {
        e.preventDefault()
        const body: CreateProviderInput = { preset: preset.key }
        const cleaned = cleanKey(key)
        if (cleaned) body.api_key = cleaned
        const chosen = model.trim()
        if (chosen) body.default_model = chosen
        onSubmit(body, () => {
          setKey('')
        })
      }}
    >
      <h2 className="text-xl font-semibold">
        <bdi dir="auto">{preset.name}</bdi>
      </h2>
      <ProblemList error={error} />
      <div className="flex flex-col gap-1.5">
        <label htmlFor={keyId} className="text-sm font-medium">
          {preset.local ? t('key.labelOptional') : t('key.label')}
        </label>
        <SecretInput id={keyId} value={key} onChange={setKey} required={!preset.local} disabled={pending} />
        <p className="text-xs text-muted-foreground">{t('key.help')}</p>
      </div>
      <div className="flex flex-col gap-1.5">
        <label htmlFor={modelId} className="text-sm font-medium">
          {t('defaultModel.optional')}
        </label>
        <Input
          id={modelId}
          dir="ltr"
          value={model}
          disabled={pending}
          onChange={(e) => {
            setModel(e.target.value)
          }}
        />
        <p className="text-xs text-muted-foreground">{t('defaultModel.help')}</p>
      </div>
      <Button type="submit" className="self-start" disabled={pending}>
        {pending ? t('add.adding') : t('add.submit')}
      </Button>
    </form>
  )
}
