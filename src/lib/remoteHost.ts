import { useStore } from '../store'
import { api, decode, encode, effectiveSyncUrl } from './sync'
import { decide } from './permissions'
import type { Decision, PermissionMode } from './permissions'
import { isDesktop } from './desktop'
import { uid } from './utils'
import type { Chat } from '../types'

/**
 * Remote Code mode, desktop side. When switched on (this computer only), the app tells the sync server it is
 * available, picks up commands sent from the phone (new session, message, stop, approve) and publishes the Code
 * sessions it is running so the phone can follow along. All of it is end-to-end encrypted with the sync passphrase;
 * the server only relays opaque text. The work itself (terminal, files, git) runs here, on this computer.
 */
const KEY = 'koko-remote-host'
export interface RemoteHostCfg { enabled: boolean; hostId: string; name: string }

export function remoteCfg(): RemoteHostCfg {
  try {
    const c = JSON.parse(localStorage.getItem(KEY) ?? '{}')
    return { enabled: !!c.enabled, hostId: c.hostId || 'h' + uid(), name: c.name || defaultName() }
  } catch { return { enabled: false, hostId: 'h' + uid(), name: defaultName() } }
}
const defaultName = () => (navigator.platform || 'Computer').replace(/^Mac.*/, 'Mac').replace(/^Win.*/, 'Windows PC').replace(/^Linux.*/, 'Linux PC')
export function saveRemoteCfg(c: RemoteHostCfg) {
  try { localStorage.setItem(KEY, JSON.stringify(c)) } catch { /* ignore */ }
  window.dispatchEvent(new Event('koko-remote'))
  if (!c.enabled) void leave(c.hostId)
  else kick()
}

export interface RemoteStatus { phase: 'off' | 'connecting' | 'online' | 'error'; message?: string; lastCmd?: number }
let status: RemoteStatus = { phase: 'off' }
export const remoteStatus = () => status
const setStatus = (s: RemoteStatus) => { status = s; window.dispatchEvent(new Event('koko-remote')) }

const watched = new Map<string, number>() // chatId -> last time the phone looked at it
const published = new Map<string, string>() // key -> last JSON sent
let timer: ReturnType<typeof setTimeout> | undefined
let started = false
let busy = false

const sendable = () => { const s = useStore.getState().sync; return s.token ? { url: effectiveSyncUrl(s.url), token: s.token } : null }

async function leave(hostId: string) {
  const a = sendable()
  published.clear(); watched.clear()
  setStatus({ phase: 'off' })
  if (a) await api(a, '/v1/remote/leave', { body: { hostId } }).catch(() => {})
}

function kick(ms = 100) { clearTimeout(timer); timer = setTimeout(() => void tick(), ms) }

export function startRemoteHost() {
  if (started || !isDesktop()) return
  started = true
  window.addEventListener('focus', () => kick(200))
  kick(1500)
}

/** A session started from the phone has no model yet: give it the one this computer's Code chats use, else the selected one, else the first available. */
function ensureModel(chatId: string) {
  const s = useStore.getState()
  const chat = s.chats.find((c) => c.id === chatId)
  if (!chat) return
  const ok = (pid?: string, m?: string) => !!pid && !!m && s.providers.some((p) => p.id === pid && (p.models.length === 0 || p.models.some((x) => x.id === m)))
  if (ok(chat.providerId, chat.model)) return
  const recent = s.chats.filter((c) => c.mode === 'code' && c.id !== chatId && ok(c.providerId, c.model)).sort((a, b) => b.updatedAt - a.updatedAt)[0]
  const pick = ok(s.selected?.providerId, s.selected?.model) ? s.selected! : recent ? { providerId: recent.providerId!, model: recent.model! } : (() => { const p = s.providers.find((x) => x.models.length); return p ? { providerId: p.id, model: p.models[0].id } : null })()
  if (pick) useStore.setState((st) => ({ chats: st.chats.map((c) => (c.id === chatId ? { ...c, providerId: pick.providerId, model: pick.model } : c)) }))
}

const codeChats = () => useStore.getState().chats.filter((c) => c.mode === 'code' && !c.sub)

const clip = (s: unknown, n: number) => (typeof s === 'string' && s.length > n ? s.slice(0, n) + '\n… (cut for the phone)' : s)

/** The chat as the phone should see it: no images, tool output cut short, as many recent messages as fit. */
function slimChat(c: Chat): Chat {
  const slim = (m: any) => ({
    ...m,
    attachments: (m.attachments ?? []).map((a: any) => ({ ...a, dataUrl: undefined, data: undefined, text: clip(a.text, 2000) })),
    artifacts: (m.artifacts ?? []).map((a: any) => ({ ...a, content: a.kind === 'image' || a.kind === 'video' ? '' : clip(a.content, 20000) })),
    blocks: (m.blocks ?? []).map((b: any) => ({ ...b, output: clip(b.output, 3000), result: clip(b.result, 3000), args: b.args && JSON.stringify(b.args).length > 6000 ? { _cut: true, ...Object.fromEntries(Object.entries(b.args).map(([k, v]) => [k, clip(v, 1500)])) } : b.args })),
  })
  let msgs = c.messages.map(slim)
  while (msgs.length > 2 && JSON.stringify(msgs).length > 560_000) msgs = msgs.slice(Math.ceil(msgs.length / 4))
  return { ...c, messages: msgs } as Chat
}

async function put(a: { url: string; token: string }, hostId: string, key: string, value: unknown) {
  const json = JSON.stringify(value)
  if (published.get(key) === json) return
  const sync = useStore.getState().sync
  await api(a, '/v1/remote/state/put', { body: { hostId, key, data: await encode(sync, value) } })
  published.set(key, json)
}

async function publish(a: { url: string; token: string }, cfg: RemoteHostCfg) {
  const s = useStore.getState()
  const chats = codeChats()
  const pend = Object.values(s.approvals)
  const index = {
    at: 0,
    name: cfg.name,
    folders: [...new Set([...s.recentFolders, ...chats.map((c) => c.cwd).filter(Boolean) as string[]])].slice(0, 20),
    model: s.selected ?? null,
    chats: chats.slice(0, 60).map((c) => ({ id: c.id, title: c.title, cwd: c.cwd, updatedAt: c.updatedAt, running: !!s.streaming[c.id], pending: pend.filter((p) => p.chatId === c.id).length, perm: s.codePerm[c.id] ?? s.settings.codeDefaultPermission ?? 'auto' })),
  }
  await put(a, cfg.hostId, 'index', index)
  const cut = Date.now() - 3 * 60_000
  for (const [id, at] of watched) {
    if (at < cut) { watched.delete(id); continue }
    const c = chats.find((x) => x.id === id)
    if (!c) continue
    await put(a, cfg.hostId, 'chat:' + id, { chat: slimChat(c), running: !!s.streaming[id], approvals: pend.filter((p) => p.chatId === id), perm: s.codePerm[id] ?? s.settings.codeDefaultPermission ?? 'auto' })
  }
}

async function handle(raw: string) {
  const sync = useStore.getState().sync
  let c: any
  try { c = await decode(sync, raw) } catch { return }
  const st = useStore.getState()
  const known = (cwd: string) => st.recentFolders.includes(cwd) || codeChats().some((x) => x.cwd === cwd)
  const mine = (id: unknown) => codeChats().find((x) => x.id === id)
  switch (c?.t) {
    case 'watch': if (mine(c.chatId)) watched.set(c.chatId, Date.now()); break
    case 'new': {
      const cwd = String(c.cwd ?? '')
      const text = String(c.text ?? '').trim()
      if (!cwd || !text || !known(cwd)) break // only folders already used on this computer
      const chat: Chat = { id: /^[\w-]{6,40}$/.test(String(c.id ?? '')) && !useStore.getState().chats.some((x) => x.id === c.id) ? String(c.id) : uid(), title: 'New session', createdAt: Date.now(), updatedAt: Date.now(), messages: [], mode: 'code', cwd } as Chat
      useStore.setState((s) => ({ chats: [chat, ...s.chats] }))
      watched.set(chat.id, Date.now())
      ensureModel(chat.id)
      void useStore.getState().send(text, [], undefined, undefined, chat.id)
      break
    }
    case 'send': {
      const chat = mine(c.chatId)
      if (!chat || !String(c.text ?? '').trim()) break
      watched.set(chat.id, Date.now())
      ensureModel(chat.id)
      void st.send(String(c.text), [], undefined, undefined, chat.id)
      break
    }
    case 'retry': {
      const chat = mine(c.chatId)
      if (!chat || st.streaming[chat.id]) break
      const last = chat.messages[chat.messages.length - 1]
      if (last?.role !== 'assistant') break
      watched.set(chat.id, Date.now())
      ensureModel(chat.id)
      void st.regenerate(chat.id, last.id)
      break
    }
    case 'stop': if (mine(c.chatId)) st.stop(c.chatId); break
    case 'approve': {
      const a = st.approvals[String(c.approvalId)]
      const d = String(c.decision) as Decision
      if (a && ['once', 'always', 'session', 'deny'].includes(d)) decide(a.id, d)
      break
    }
    case 'model': {
      const chat = mine(c.chatId)
      if (chat && st.providers.some((p) => p.id === c.providerId && p.models.some((m) => m.id === c.model))) useStore.setState((s) => ({ chats: s.chats.map((x) => (x.id === chat.id ? { ...x, providerId: String(c.providerId), model: String(c.model) } : x)) }))
      break
    }
    case 'perm': if (mine(c.chatId) && ['ask', 'acceptEdits', 'auto'].includes(c.mode)) st.setCodePerm(c.chatId, c.mode as PermissionMode); break
  }
}

async function tick() {
  if (busy) return
  const cfg = remoteCfg()
  const a = sendable()
  if (!cfg.enabled || !a) { setStatus({ phase: 'off', message: cfg.enabled ? 'Sign in to sync first.' : undefined }); timer = setTimeout(() => void tick(), 5000); return }
  busy = true
  let next = 2000
  try {
    if (status.phase !== 'online') setStatus({ phase: 'connecting' })
    const r = await api<{ cmds: string[] }>(a, '/v1/remote/poll', { body: { hostId: cfg.hostId, name: cfg.name } })
    for (const raw of r.cmds) await handle(raw)
    await publish(a, cfg)
    setStatus({ phase: 'online', lastCmd: r.cmds.length ? Date.now() : status.lastCmd })
    next = r.cmds.length || Object.keys(useStore.getState().streaming).length ? 1000 : 2000
  } catch (e: any) {
    setStatus({ phase: 'error', message: e?.message ?? 'Could not reach the sync server.' })
    next = 8000
  } finally { busy = false }
  clearTimeout(timer)
  timer = setTimeout(() => void tick(), next)
}
