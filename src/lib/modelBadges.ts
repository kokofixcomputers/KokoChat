import type { ModelInfo } from '../types'

export type CapIcon = 'reasoning' | 'vision' | 'tools' | 'long'
export interface Badge { label: string; hint: string; tone: 'free' | 'plain'; icon?: CapIcon }

/**
 * Gemini API models whose text input and output are "Free of charge" in the Free Tier column of
 * https://ai.google.dev/gemini-api/docs/pricing, checked 2026-11-27. Google's model list does not say this, so it has to
 * be kept here. Exact ids only: a new or renamed model gets no badge until it is checked. (Chat models only.)
 */
const GEMINI_FREE = new Set([
  'gemini-4-hydrogen', 'gemini-3.8-flash', 'gemini-3.6-flash', 'gemini-3.5-flash-lite', 'gemini-3.1-flash-lite',
  'gemini-3-flash-preview', 'gemini-2.5-pro', 'gemini-2.5-flash', 'gemini-2.5-flash-lite',
])

export function modelBadges(preset: string, id: string, info?: ModelInfo, baseUrl = ''): Badge[] {
  const out: Badge[] = []
  // OpenRouter names its free variants. Zero prices alone are not enough: some per-request models list them too.
  if (preset === 'openrouter' && (id.endsWith(':free') || id === 'openrouter/free'))
    out.push({ label: 'Free', hint: 'Free on OpenRouter, with rate limits', tone: 'free' })
  const google = preset === 'gemini' || baseUrl.includes('//generativelanguage.googleapis.com/')
  if (google && (GEMINI_FREE.has(id) || id.startsWith('gemma-4')))
    out.push({ label: 'Free tier', hint: 'Has a free tier in the Gemini API, with rate limits. A project with billing turned on is charged. Google may use free-tier data to improve its products.', tone: 'free' })
  // a local server can also pass requests on to a hosted model, which its name says
  if ((preset === 'ollama' || preset === 'lmstudio') && !/cloud/i.test(id) && (!baseUrl || /\/\/(localhost|127\.|\[::1\])/.test(baseUrl)))
    out.push({ label: 'Local', hint: 'Runs on your computer, with no API charges', tone: 'free' })
  const c = modelCaps(id, info)
  if (c.reasoning) out.push({ label: 'Reasoning', hint: 'Thinks before answering (reasoning model)', tone: 'plain', icon: 'reasoning' })
  if (c.vision) out.push({ label: 'Vision', hint: 'Accepts images', tone: 'plain', icon: 'vision' })
  if (c.tools) out.push({ label: 'Tools', hint: 'Supports tool calling (web search, artifacts, integrations)', tone: 'plain', icon: 'tools' })
  if (c.long) out.push({ label: 'Long context', hint: 'Context window of about 1 million tokens', tone: 'plain', icon: 'long' })
  return out
}

export interface Caps { reasoning?: boolean; vision?: boolean; tools?: boolean; long?: boolean }

/**
 * What a model can do, worked out from its name (and from the server's own list when it says). Provider-independent on purpose:
 * the same id shows up on OpenRouter, Together, Groq and so on. These are best-effort and follow each vendor's public model docs;
 * an unknown id gets no icons rather than a wrong one.
 */
export function modelCaps(rawId: string, info?: Pick<ModelInfo, 'vision' | 'reasoning' | 'tools'>): Caps {
  const id = rawId.split('/').pop()!.split(':')[0].toLowerCase()
  const c: Caps = {}
  const on = (k: keyof Caps, v: boolean) => { if (v) c[k] = true }
  // OpenAI
  if (/^(o\d|gpt-(?:[5-9]|\d{2,})|gpt-4|gpt-3|codex|chatgpt)/.test(id)) {
    on('reasoning', /^(o\d|gpt-(?:[5-9]|\d{2,})|codex)/.test(id) && !/chat-latest/.test(id))
    on('vision', /^(gpt-4o|gpt-4\.1|gpt-4\.5|gpt-4-turbo|gpt-4-vision|gpt-(?:[5-9]|\d{2,})|o1(?!-(mini|preview))|o[34]|chatgpt-4o)/.test(id))
    on('tools', !/^(o1-mini|o1-preview|chatgpt|gpt-3\.5-turbo-instruct)/.test(id) && !/(instruct|audio|realtime|transcribe|tts|image|search-preview)/.test(id))
    on('long', /^gpt-4\.1/.test(id))
  }
  if (/^gpt-oss/.test(id)) { on('reasoning', true); on('tools', true) }
  // Cohere
  if (/^(command|c4ai|aya)/.test(id)) {
    on('reasoning', /reasoning/.test(id))
    on('vision', /vision/.test(id))
    on('tools', /^command-(a|r)/.test(id) && !/(vision|translate)/.test(id))
  }
  // Google
  if (/^(gemini|gemma)/.test(id)) {
    on('reasoning', /^gemini-(2\.5|3|4)/.test(id))
    on('vision', /^gemini/.test(id) || /^gemma-(3|4)/.test(id))
    on('tools', /^gemini/.test(id) || /^gemma-4/.test(id))
    on('long', /^gemini-(1\.5|2|3|4)/.test(id))
  }
  // Anthropic
  if (/^claude/.test(id)) {
    on('reasoning', /claude-(3-7|(opus|sonnet|haiku)-[4-9])/.test(id))
    on('vision', !/claude-(2|instant)/.test(id))
    on('tools', !/claude-(2|instant)/.test(id))
  }
  // xAI
  if (/^grok/.test(id)) {
    on('reasoning', /(grok-3-mini|grok-4|reasoning)/.test(id) && !/non-reasoning/.test(id))
    on('vision', /(grok-4|vision)/.test(id))
    on('tools', true)
  }
  // DeepSeek, Qwen, GLM, Mistral, Llama
  if (/^deepseek/.test(id)) { on('reasoning', /(r1|reasoner|v3\.[12])/.test(id)); on('tools', /(chat|reasoner|v3)/.test(id)) }
  if (/^(qwen|qwq|qvq)/.test(id)) { on('reasoning', /(qwen3|qwq|qvq|thinking)/.test(id)); on('vision', /(vl|qvq)/.test(id)); on('tools', /^qwen(-|2\.5|3)/.test(id)) }
  if (/^glm/.test(id)) { on('reasoning', /glm-(4\.[5-9]|[5-9])/.test(id)); on('vision', /glm-.*v/.test(id)); on('tools', /glm-4/.test(id)) }
  if (/^(mistral|ministral|magistral|open-mistral|codestral|pixtral|devstral)/.test(id)) {
    on('reasoning', /magistral/.test(id)); on('vision', /(pixtral|mistral-(medium|small)|mistral-large-(3|latest))/.test(id))
    on('tools', /(mistral-(large|medium|small)|codestral|ministral|devstral|magistral|pixtral-large|open-mistral-nemo)/.test(id))
  }
  if (/llama-?(3\.[1-3]|4)/.test(id)) { on('tools', true); on('vision', /(llama-?3\.2.*vision|llama-?4)/.test(id)); on('long', /llama-?4-scout/.test(id)) }
  // whatever the server's own list says
  if (info?.vision) c.vision = true
  if (info?.reasoning) c.reasoning = true
  if (info?.tools) c.tools = true
  return c
}

/** What a server's model list says a model can do. Only OpenRouter and a few others say anything. */
export function capabilities(m: any): Pick<ModelInfo, 'vision' | 'reasoning' | 'tools'> {
  const inputs = m?.architecture?.input_modalities ?? m?.input_modalities
  return {
    ...(Array.isArray(inputs) && inputs.includes('image') ? { vision: true } : {}),
    ...(Array.isArray(m?.supported_parameters) && m.supported_parameters.includes('reasoning') ? { reasoning: true } : {}),
    ...(Array.isArray(m?.supported_parameters) && m.supported_parameters.includes('tools') ? { tools: true } : {}),
  }
}
