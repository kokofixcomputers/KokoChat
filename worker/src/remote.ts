import { HttpError, now, type Env } from './util'

/**
 * Relay for remote Code mode. The desktop app (the "host") registers itself, polls for commands and publishes
 * state; the phone sends commands and reads state. Everything private (commands and chat content) is end-to-end
 * encrypted by the apps with the sync passphrase, so this only moves opaque strings.
 */
const MAX = 900_000
const ID_RE = /^[\w-]{3,64}$/
const KEY_RE = /^[\w:.-]{1,80}$/
const OFFLINE_MS = 25_000

const idOf = (v: unknown) => { const s = String(v ?? ''); if (!ID_RE.test(s)) throw new HttpError(400, 'Bad host id.'); return s }
const dataOf = (v: unknown) => { const s = typeof v === 'string' ? v : ''; if (!s) throw new HttpError(400, 'Missing data.'); if (s.length > MAX) throw new HttpError(413, 'That is too large to relay.'); return s }

/** Host: say hello and fetch the commands waiting for it. */
export async function poll(env: Env, userId: string, body: any) {
  const host = idOf(body?.hostId)
  const name = String(body?.name ?? 'Computer').slice(0, 80)
  const t = now()
  await env.DB.prepare('INSERT INTO remote_hosts (user_id, host_id, name, seen) VALUES (?, ?, ?, ?) ON CONFLICT (user_id, host_id) DO UPDATE SET name = excluded.name, seen = excluded.seen').bind(userId, host, name, t).run()
  const rows = await env.DB.prepare('SELECT id, data FROM remote_cmds WHERE user_id = ? AND host_id = ? ORDER BY id LIMIT 50').bind(userId, host).all<{ id: number; data: string }>()
  const cmds = rows.results ?? []
  if (cmds.length) await env.DB.prepare('DELETE FROM remote_cmds WHERE user_id = ? AND host_id = ? AND id <= ?').bind(userId, host, cmds[cmds.length - 1].id).run()
  await env.DB.prepare('DELETE FROM remote_cmds WHERE created < ?').bind(t - 86_400_000).run()
  return { cmds: cmds.map((c) => c.data) }
}

/** Host: it was switched off. */
export async function leave(env: Env, userId: string, body: any) {
  const host = idOf(body?.hostId)
  await env.DB.batch([
    env.DB.prepare('DELETE FROM remote_hosts WHERE user_id = ? AND host_id = ?').bind(userId, host),
    env.DB.prepare('DELETE FROM remote_state WHERE user_id = ? AND host_id = ?').bind(userId, host),
    env.DB.prepare('DELETE FROM remote_cmds WHERE user_id = ? AND host_id = ?').bind(userId, host),
  ])
  return { ok: true }
}

export async function hosts(env: Env, userId: string) {
  const t = now()
  const r = await env.DB.prepare('SELECT host_id, name, seen FROM remote_hosts WHERE user_id = ? ORDER BY seen DESC').bind(userId).all<{ host_id: string; name: string; seen: number }>()
  return { hosts: (r.results ?? []).map((h) => ({ id: h.host_id, name: h.name, seen: h.seen, online: t - h.seen < OFFLINE_MS })) }
}

/** Phone: queue a command for a host. */
export async function command(env: Env, userId: string, body: any) {
  const host = idOf(body?.hostId)
  const own = await env.DB.prepare('SELECT 1 AS x FROM remote_hosts WHERE user_id = ? AND host_id = ?').bind(userId, host).first()
  if (!own) throw new HttpError(404, 'That computer is not set up for remote access.')
  await env.DB.prepare('INSERT INTO remote_cmds (user_id, host_id, data, created) VALUES (?, ?, ?, ?)').bind(userId, host, dataOf(body?.data), now()).run()
  return { ok: true }
}

/** Host: publish a state document. */
export async function putState(env: Env, userId: string, body: any) {
  const host = idOf(body?.hostId)
  const key = String(body?.key ?? '')
  if (!KEY_RE.test(key)) throw new HttpError(400, 'Bad key.')
  const t = now()
  await env.DB.prepare('INSERT INTO remote_state (user_id, host_id, key, rev, data, updated) VALUES (?, ?, ?, 1, ?, ?) ON CONFLICT (user_id, host_id, key) DO UPDATE SET rev = rev + 1, data = excluded.data, updated = excluded.updated').bind(userId, host, key, dataOf(body?.data), t).run()
  return { ok: true }
}

/** Phone: read a state document, or nothing new when its revision has not moved. */
export async function getState(env: Env, userId: string, body: any) {
  const host = idOf(body?.hostId)
  const key = String(body?.key ?? '')
  if (!KEY_RE.test(key)) throw new HttpError(400, 'Bad key.')
  const row = await env.DB.prepare('SELECT rev, data, updated FROM remote_state WHERE user_id = ? AND host_id = ? AND key = ?').bind(userId, host, key).first<{ rev: number; data: string; updated: number }>()
  if (!row) return { rev: 0 }
  if (Number(body?.rev) === row.rev) return { rev: row.rev, same: true }
  return { rev: row.rev, data: row.data, updated: row.updated }
}
