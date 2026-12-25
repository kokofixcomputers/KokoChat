import { BROWSER_TOOLS, LOOK_ONLY } from './browser'
import { koko } from './desktop'
import { rootOf } from './permissions'
import { TODO_TOOL } from './todos'
import { ARTIFACT_TOOLS } from './artifactTools'
import { TASK_TOOLS, isTopicChat, unattendedRuns } from './tasks'
import type { McpServer, Provider, Settings } from '../types'
import { buildMcp } from './mcp'
import { imageProviderPref } from './imagegen'
import { AGENT_TOOLS, isSubChat } from './agents'
import { pluginTools } from './plugins'
import { MEMORY_TOOLS } from './memory'
import { CODE_GENERATE_IMAGE, CODE_TOOLS, isCodeChat } from './codeTools'
import { integrationTools } from './integrations'
import { APP_TOOLS, appControlAvailable } from './appControl'
import { pickProvider } from './speech'
import { ASK_USER, CREATE_ARTIFACT, CREATE_PRESENTATION, GENERATE_IMAGE, GENERATE_VIDEO, READ_URL, SANDBOX_TOOLS, WEB_SEARCH, type ToolDef } from './tools'

/** The tools that will be offered to the model right now. */
/** What a topic on the Tasks page can use. A scheduled run gets nothing that would stop and wait for the user. */
function topicTools(o: { settings: Settings; providers: Provider[]; mcpServers: McpServer[]; chatId?: string }): ToolDef[] {
  const sub = isSubChat(o.chatId), quiet = unattendedRuns.has(o.chatId ?? '') || sub
  const t: ToolDef[] = []
  if (o.settings.searchEnabled && o.settings.tavilyKey) t.push(WEB_SEARCH, READ_URL)
  // the side panel's browser (desktop apps); a scheduled run only gets to look
  if (koko()?.browser) t.push(...(unattendedRuns.has(rootOf(o.chatId ?? '')) ? BROWSER_TOOLS.filter((b) => LOOK_ONLY.has(b.name)) : BROWSER_TOOLS))
  t.push(TODO_TOOL, CREATE_ARTIFACT, ...ARTIFACT_TOOLS, CREATE_PRESENTATION, ...integrationTools(o.settings, o.chatId), ...pluginTools())
  if (o.settings.memory.enabled && o.settings.memory.auto) t.push(...MEMORY_TOOLS)
  if (o.settings.image.enabled && pickProvider(o.providers, o.settings.image.providerId, [imageProviderPref(o.settings.image.model)])) t.push(GENERATE_IMAGE)
  if (!sub) t.push(...TASK_TOOLS, ...AGENT_TOOLS)
  if (!quiet) {
    t.push(ASK_USER)
    if (o.settings.appControl && appControlAvailable()) t.push(...APP_TOOLS)
  }
  if (o.settings.sandbox.enabled && o.settings.sandbox.apiKey.trim()) t.push(...SANDBOX_TOOLS)
  t.push(...buildMcp(o.mcpServers).defs)
  return t
}

export const toolList = (o: { settings: Settings; providers: Provider[]; mcpServers: McpServer[]; isolated?: boolean; chatId?: string }): ToolDef[] => {
  if (isTopicChat(o.chatId) && !o.isolated) return topicTools(o)
  const t: ToolDef[] = []
  if (o.settings.searchEnabled && o.settings.tavilyKey) t.push(WEB_SEARCH, READ_URL)
  // Code mode: the coding tools, plus web search, images and any MCP servers
  if (isCodeChat(o.chatId)) {
    const c: ToolDef[] = [...CODE_TOOLS]
    if (o.settings.searchEnabled && o.settings.tavilyKey) c.push(WEB_SEARCH, READ_URL)
    if (o.settings.image.enabled && pickProvider(o.providers, o.settings.image.providerId, [imageProviderPref(o.settings.image.model)])) c.push(CODE_GENERATE_IMAGE)
    if (!isSubChat(o.chatId)) c.push(...AGENT_TOOLS)
    if (o.settings.appControl && appControlAvailable()) c.push(...APP_TOOLS)
    c.push(...pluginTools())
    if (o.settings.memory.enabled && o.settings.memory.auto) c.push(...MEMORY_TOOLS)
    c.push(...buildMcp(o.mcpServers).defs)
    return c
  }
  // isolated runs (model comparison) only get read-only web tools: nothing interactive or side-effecting
  if (o.isolated) return t
  t.push(...integrationTools(o.settings, o.chatId))
  t.push(...pluginTools())
  if (o.settings.memory.enabled && o.settings.memory.auto) t.push(...MEMORY_TOOLS)
  if (o.settings.artifactsEnabled) t.push(CREATE_ARTIFACT, CREATE_PRESENTATION)
  if (o.settings.image.enabled && pickProvider(o.providers, o.settings.image.providerId, [imageProviderPref(o.settings.image.model)])) t.push(GENERATE_IMAGE)
  if (o.settings.video.enabled && pickProvider(o.providers, o.settings.video.providerId, [/^gemini-/.test(o.settings.video.model) ? 'gemini' : 'openai'])) t.push(GENERATE_VIDEO)
  t.push(ASK_USER)
  if (o.settings.appControl && appControlAvailable()) t.push(...APP_TOOLS)
  if (o.settings.sandbox.enabled && o.settings.sandbox.apiKey.trim()) t.push(...SANDBOX_TOOLS)
  t.push(...buildMcp(o.mcpServers).defs)
  return t
}
