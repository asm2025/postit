import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { messageFor } from '@/api/errors'
import { ErrorText } from '@/components/kit/ErrorText'
import { FormField } from '@/components/kit/FormField'
import { OptionSelect } from '@/components/kit/OptionSelect'
import { PageHeader } from '@/components/kit/PageHeader'
import { TagInput } from '@/components/kit/TagInput'
import { Button } from '@/components/ui/button'
import { Textarea } from '@/components/ui/textarea'
import { SUPPORTED } from '@/i18n/locales'
import { useAccess } from '@/workspace/useAccess'
import { useBrandProfile, useSaveBrandProfile, type BrandProfile } from './queries'

const MAX_EXAMPLES = 5

function languageName(tag: string): string {
  try {
    return new Intl.DisplayNames([tag], { type: 'language', languageDisplay: 'dialect' }).of(tag) ?? tag
  } catch {
    return tag
  }
}

function BrandForm({ profile, canEdit }: { profile: BrandProfile; canEdit: boolean }) {
  const { t } = useTranslation(['brand', 'common'])
  const save = useSaveBrandProfile()
  const [description, setDescription] = useState(profile.description)
  const [audience, setAudience] = useState(profile.audience)
  const [offerings, setOfferings] = useState(profile.offerings)
  const [avoid, setAvoid] = useState(profile.avoid_words)
  const [language, setLanguage] = useState(profile.default_language ?? '')
  const [examples, setExamples] = useState(profile.examples)
  const [saved, setSaved] = useState(false)
  const touch = () => {
    setSaved(false)
  }

  return (
    <form
      className="flex max-w-2xl flex-col gap-5"
      onSubmit={(e) => {
        e.preventDefault()
        save.mutate(
          {
            description,
            audience,
            offerings,
            avoid_words: avoid,
            default_language: language === '' ? null : language,
            examples: examples.filter((x) => x.trim() !== ''),
          },
          {
            onSuccess: () => {
              setSaved(true)
            },
          },
        )
      }}
    >
      <FormField label={t('brand:description')}>
        <Textarea
          dir="auto"
          disabled={!canEdit}
          value={description}
          onChange={(e) => {
            setDescription(e.target.value)
            touch()
          }}
        />
      </FormField>
      <FormField label={t('brand:audience')}>
        <Textarea
          dir="auto"
          disabled={!canEdit}
          value={audience}
          onChange={(e) => {
            setAudience(e.target.value)
            touch()
          }}
        />
      </FormField>
      <FormField label={t('brand:offerings')}>
        <Textarea
          dir="auto"
          disabled={!canEdit}
          value={offerings}
          onChange={(e) => {
            setOfferings(e.target.value)
            touch()
          }}
        />
      </FormField>
      <div className="flex flex-col gap-1 text-sm">
        <span>{t('brand:avoid')}</span>
        <TagInput
          label={t('brand:avoid')}
          value={avoid}
          disabled={!canEdit}
          onChange={(v) => {
            setAvoid(v)
            touch()
          }}
        />
      </div>
      <div className="flex flex-col gap-1 text-sm">
        <span>{t('brand:defaultLanguage')}</span>
        <OptionSelect
          aria-label={t('brand:defaultLanguage')}
          value={language}
          anyLabel={t('brand:noLanguage')}
          disabled={!canEdit}
          options={SUPPORTED.map((l) => ({ value: l, label: languageName(l) }))}
          onChange={(v) => {
            setLanguage(v)
            touch()
          }}
        />
      </div>
      <fieldset className="flex flex-col gap-2">
        <legend className="text-sm font-medium">{t('brand:examples')}</legend>
        <p className="text-xs text-muted-foreground">{t('brand:examplesHint')}</p>
        {examples.map((text, i) => (
          <div key={i} className="flex items-start gap-2">
            <Textarea
              dir="auto"
              aria-label={t('brand:example', { n: i + 1 })}
              disabled={!canEdit}
              value={text}
              onChange={(e) => {
                setExamples(examples.map((x, j) => (j === i ? e.target.value : x)))
                touch()
              }}
            />
            {canEdit && (
              <Button
                type="button"
                variant="outline"
                size="sm"
                aria-label={t('brand:removeExample', { n: i + 1 })}
                onClick={() => {
                  setExamples(examples.filter((_, j) => j !== i))
                  touch()
                }}
              >
                {t('common:actions.delete')}
              </Button>
            )}
          </div>
        ))}
        {canEdit && (
          <Button
            type="button"
            variant="outline"
            className="w-fit"
            disabled={examples.length >= MAX_EXAMPLES}
            onClick={() => {
              setExamples([...examples, ''])
              touch()
            }}
          >
            {t('brand:addExample')}
          </Button>
        )}
      </fieldset>
      <ErrorText error={save.error ? messageFor(save.error) : null} />
      {canEdit && (
        <div className="flex items-center gap-3">
          <Button type="submit" disabled={save.isPending}>
            {t('brand:save')}
          </Button>
          {saved && (
            <span role="status" className="text-sm text-muted-foreground">
              {t('brand:saved')}
            </span>
          )}
        </div>
      )}
    </form>
  )
}

/** What the drafter knows about the brand. Anyone with access can read it; editing needs `edit`. */
export function BrandProfilePage() {
  const { t } = useTranslation('brand')
  const canEdit = useAccess().atLeast('edit')
  const profile = useBrandProfile()
  return (
    <div className="flex flex-1 flex-col gap-6">
      <PageHeader title={t('title')}>
        <p className="text-sm text-muted-foreground">{t('intro')}</p>
      </PageHeader>
      {profile.isError && <ErrorText error={profile.error} />}
      {profile.data && <BrandForm profile={profile.data} canEdit={canEdit} />}
    </div>
  )
}
