import type { components } from '@/api/schema'

type Schemas = components['schemas']

export function aiPresetFixture(over: Partial<Schemas['AiPresetDto']> = {}): Schemas['AiPresetDto'] {
  return {
    available: true,
    base_url: 'https://api.example.test/v1',
    guide_url: 'https://example.test/keys',
    key: 'hosted-one',
    local: false,
    name: 'Hosted One',
    protocol: 'openai-compatible',
    subscription_note: false,
    ...over,
  }
}

export function aiModelFixture(over: Partial<Schemas['AiModelDto']> = {}): Schemas['AiModelDto'] {
  return { id: 'model-a', images: true, kind: 'text', source: 'config', name: null, ...over }
}

export function aiOwnerProviderFixture(
  over: Partial<Schemas['AiOwnerProviderDto']> = {},
): Schemas['AiOwnerProviderDto'] {
  return {
    base_url: 'https://api.example.test/v1',
    default_model: 'model-a',
    has_key: true,
    header_names: [],
    id: '00000000-0000-7000-8000-0000000000b1',
    is_default: true,
    lists_models: true,
    models: [aiModelFixture()],
    name: 'Hosted One',
    preset: 'hosted-one',
    protocol: 'openai-compatible',
    view: 'owner',
    ...over,
  }
}

export function aiDelegateProviderFixture(
  over: Partial<Schemas['AiDelegateProviderDto']> = {},
): Schemas['AiDelegateProviderDto'] {
  return {
    default_model: 'model-a',
    id: '00000000-0000-7000-8000-0000000000b1',
    is_default: true,
    lists_models: true,
    models: [aiModelFixture()],
    name: 'Hosted One',
    preset: 'hosted-one',
    view: 'delegate',
    ...over,
  }
}

export function aiModelListFixture(over: Partial<Schemas['AiModelListDto']> = {}): Schemas['AiModelListDto'] {
  return { models: [aiModelFixture()], ...over }
}

export function aiGenerationFixture(over: Partial<Schemas['AiGenerationDto']> = {}): Schemas['AiGenerationDto'] {
  return {
    actor: '00000000-0000-7000-8000-000000000001',
    created_at: '2026-11-20T10:00:00Z',
    id: '00000000-0000-7000-8000-0000000000c1',
    input_tokens: 120,
    mode: 'post',
    model: 'model-a',
    outcome: 'ok',
    output_tokens: 80,
    post_id: null,
    prompt: null,
    provider_id: '00000000-0000-7000-8000-0000000000b1',
    provider_name: 'Hosted One',
    ...over,
  }
}
