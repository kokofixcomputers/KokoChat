import Foundation

/// The JavaScript runtime plugins run in. It is a port of the web app's plugin host (src/lib/plugins.ts), so a plugin written for
/// the website gets the same `api` here. It lives in a hidden WKWebView (real DOM, fetch, timers); whatever a plugin puts into the
/// elements Koko hands it is read back as a small tree and drawn natively (see PluginViews.swift).
enum PluginJS {
    static let page = #"""
<!doctype html><html><head><meta charset="utf-8"></head><body><div id="holder"></div><textarea id="koko-draft"></textarea><script>
(function () {
'use strict'
const post = (m) => { try { window.webkit.messageHandlers.k.postMessage(m) } catch (e) {} }
const K = window.__k = {}
for (const lv of ['log','error','warn']) { const o = console[lv]; console[lv] = function () { post({ t: 'log', m: Array.prototype.map.call(arguments, (x) => (x && x.stack) || String(x)).join(' ') }); o.apply(console, arguments) } }
window.onerror = (m, u, l) => post({ t: 'log', m: 'onerror ' + m + ' @' + l })
const API_VERSION = 1
const PERMS = ['ai', 'chat', 'network', 'storage', 'notifications']
const SLOTS = ['composer.toolbar', 'composer.status', 'message.footer', 'message.below', 'topbar', 'sidebar.footer']
const ID = /^[a-z][a-z0-9-]{1,39}$/, TOOL = /^[a-z][a-z0-9_]{0,39}$/
const msg = (e) => String((e && e.message) || e)
const clone = (v) => { try { return v === undefined ? null : JSON.parse(JSON.stringify(v)) } catch (e) { return null } }

let seq = 1
const pend = new Map()
const call = (op, args) => new Promise((res, rej) => { const i = seq++; pend.set(i, { res, rej }); post({ t: 'call', i, op, args: clone(args) }) })
K.resolve = (i, ok, v) => { const p = pend.get(i); if (!p) return; pend.delete(i); ok ? p.res(v) : p.rej(new Error(v)) }
K.ctx = { models: [], chat: null, theme: 'light' }
K.setCtx = (c) => { K.ctx = Object.assign(K.ctx, c) }

/* ---------------------------------------------------------------------------------------- manifest */
function parseManifest(source) {
  let m
  try { m = new Function('koko', '"use strict";\n' + source)({ apiVersion: API_VERSION }) }
  catch (e) { throw new Error('The plugin code failed to run: ' + msg(e)) }
  if (!m || typeof m !== 'object') throw new Error('The plugin must end with: return { id, name, activate(api) { … } }')
  if (typeof m.id !== 'string' || !ID.test(m.id)) throw new Error('The plugin needs an id of lowercase letters, numbers and dashes, for example "word-counter".')
  if (typeof m.name !== 'string' || !m.name.trim()) throw new Error('The plugin needs a name.')
  if (m.activate != null && typeof m.activate !== 'function') throw new Error('activate must be a function.')
  if (m.permissions != null && (!Array.isArray(m.permissions) || m.permissions.some((x) => typeof x !== 'string' || PERMS.indexOf(x) < 0))) throw new Error('permissions can only list: ' + PERMS.join(', ') + '.')
  const keys = new Set()
  for (const s of m.settings || []) {
    if (!s || typeof s.key !== 'string' || !s.key || typeof s.label !== 'string') throw new Error('Each setting needs a key and a label.')
    if (['boolean', 'string', 'number', 'select', 'textarea'].indexOf(s.type) < 0) throw new Error('Setting "' + s.key + '" has an unknown type "' + s.type + '".')
    if (keys.has(s.key)) throw new Error('Setting "' + s.key + '" is listed twice.')
    keys.add(s.key)
  }
  const names = new Set()
  for (const t of m.tools || []) {
    if (!t || typeof t.name !== 'string' || !TOOL.test(t.name)) throw new Error('Each tool needs a name of lowercase letters, numbers and underscores.')
    if (typeof t.description !== 'string' || typeof t.run !== 'function') throw new Error('Tool "' + t.name + '" needs a description and a run function.')
    if (names.has(t.name)) throw new Error('Tool "' + t.name + '" is listed twice.')
    names.add(t.name)
  }
  return m
}
const meta = (m) => ({
  id: m.id, name: String(m.name).trim(), version: String(m.version == null ? '1.0.0' : m.version), description: m.description, author: m.author,
  permissions: m.permissions || [],
  settings: (m.settings || []).map((s) => ({ key: s.key, label: s.label, type: s.type, default: s.default === undefined ? null : s.default, description: s.description, min: s.min, max: s.max, placeholder: s.placeholder,
    options: s.options ? s.options.map((o) => (typeof o === 'string' ? { value: o, label: o } : { value: String(o.value), label: String(o.label == null ? o.value : o.label) })) : undefined })),
  tools: (m.tools || []).map((t) => ({ name: t.name, description: t.description })),
})
K.parse = (source) => { try { return JSON.stringify({ ok: true, m: meta(parseManifest(source)) }) } catch (e) { return JSON.stringify({ ok: false, error: msg(e) }) } }

/* ---------------------------------------------------------------------------------------- views (DOM -> tree) */
const holder = document.getElementById('holder')
let nid = 1
const INLINE_SKIP = { script: 1, style: 1, template: 1, head: 1 }
function ser(n) {
  if (n.nodeType === 3) { const v = n.textContent; return v ? { k: 't', v } : null }
  if (n.nodeType !== 1) return null
  const tag = n.tagName.toLowerCase()
  if (INLINE_SKIP[tag]) return null
  if (n.hidden || (n.style && n.style.display === 'none')) return null
  if (!n.__kid) n.__kid = nid++
  const o = { k: 'e', tag, id: n.__kid, cls: n.getAttribute('class') || '', kids: [] }
  if (tag === 'svg') { o.k = 'icon'; return o }
  if (tag === 'input' || tag === 'textarea' || tag === 'select') {
    o.v = n.value == null ? '' : String(n.value); o.ph = n.getAttribute('placeholder') || ''; o.type = n.type || ''; o.checked = !!n.checked; o.dis = !!n.disabled
    if (tag === 'select') o.opts = Array.prototype.map.call(n.options, (x) => ({ v: x.value, l: x.textContent }))
    return o
  }
  if (tag === 'img') { o.v = n.getAttribute('src') || ''; return o }
  o.dis = !!n.disabled; o.title = n.getAttribute('title') || ''; o.href = n.getAttribute('href') || ''
  for (const c of n.childNodes) { const s = ser(c); if (s) o.kids.push(s) }
  return o
}
const views = new Map()
function flush(vid) {
  const v = views.get(vid); if (!v) return
  v.timer = null
  post({ t: 'view', vid, key: v.key, slot: v.slot, mid: v.mid, pid: v.pid, tree: ser(v.el).kids })
}
function schedule(vid) { const v = views.get(vid); if (v && !v.timer) v.timer = setTimeout(() => flush(vid), 24) }
function makeView(vid, info) {
  const el = document.createElement('div'); el.className = 'kp-slot-item'; holder.appendChild(el)
  const v = Object.assign({ el, timer: null, cleanup: null, obs: null }, info)
  v.obs = new MutationObserver(() => schedule(vid))
  v.obs.observe(el, { subtree: true, childList: true, characterData: true, attributes: true })
  views.set(vid, v)
  return el
}
function closeView(vid) {
  const v = views.get(vid); if (!v) return
  try { v.cleanup && v.cleanup() } catch (e) { console.error(e) }
  v.obs.disconnect(); if (v.timer) clearTimeout(v.timer); v.el.remove(); views.delete(vid)
  post({ t: 'gone', vid })
}
K.closeView = closeView
function find(v, id) {
  if (v.el.__kid === id) return v.el
  const all = v.el.querySelectorAll('*')
  for (let i = 0; i < all.length; i++) if (all[i].__kid === id) return all[i]
  return null
}
K.click = (vid, id) => { const v = views.get(vid); const el = v && find(v, id); if (el) { if (el.click) el.click(); else el.dispatchEvent(new MouseEvent('click', { bubbles: true })) } }
K.input = (vid, id, value, checked) => {
  const v = views.get(vid); const el = v && find(v, id); if (!el) return
  if (el.type === 'checkbox' || el.type === 'radio') { el.checked = !!checked; el.dispatchEvent(new Event('change', { bubbles: true })); el.dispatchEvent(new Event('input', { bubbles: true })) }
  else { el.value = value; el.dispatchEvent(new Event('input', { bubbles: true })); el.dispatchEvent(new Event('change', { bubbles: true })) }
}
K.setDraft = (t) => { document.getElementById('koko-draft').value = t }

/* ---------------------------------------------------------------------------------------- slots */
const mounts = []
const openSlots = new Map()
const postMounts = () => post({ t: 'mounts', slots: Array.from(new Set(mounts.map((m) => m.slot))) })
function instantiate(key, s, m) {
  const vid = key + '|' + m.mid
  if (views.has(vid)) return
  const listeners = new Set()
  const ctx = { data: s.data, onUpdate: (cb) => { listeners.add(cb); return () => listeners.delete(cb) } }
  const el = makeView(vid, { key, slot: s.slot, mid: m.mid, pid: m.pluginId })
  const inst = { vid, ctx, listeners }
  s.insts.set(m.mid, inst)
  try { views.get(vid).cleanup = m.fn(el, ctx) } catch (e) { console.error(e) }
  flush(vid)
}
K.slotOpen = (key, slot, data) => {
  let s = openSlots.get(key)
  if (s) { K.slotData(key, data); return }
  s = { slot, data, insts: new Map() }
  openSlots.set(key, s)
  for (const m of mounts) if (m.slot === slot) instantiate(key, s, m)
}
K.slotData = (key, data) => {
  const s = openSlots.get(key); if (!s) return
  s.data = data
  for (const inst of s.insts.values()) { inst.ctx.data = data; for (const cb of Array.from(inst.listeners)) { try { cb(data) } catch (e) { console.error(e) } } }
}
K.slotClose = (key) => { const s = openSlots.get(key); if (!s) return; for (const inst of s.insts.values()) closeView(inst.vid); openSlots.delete(key) }
function addMount(m) {
  mounts.push(m); postMounts()
  for (const [key, s] of openSlots) if (s.slot === m.slot) instantiate(key, s, m)
}
function removeMount(mid) {
  const i = mounts.findIndex((m) => m.mid === mid); if (i < 0) return
  mounts.splice(i, 1); postMounts()
  for (const s of openSlots.values()) { const inst = s.insts.get(mid); if (inst) { closeView(inst.vid); s.insts.delete(mid) } }
}

/* ---------------------------------------------------------------------------------------- modals, panels */
const modals = new Map()
K.modalResult = (mid, idx) => { const m = modals.get(mid); if (!m) return; m.close(idx < 0 ? m.dv : (m.actions[idx].value !== undefined ? m.actions[idx].value : m.actions[idx].label)) }
const panels = []
const postPanels = () => post({ t: 'panels', list: panels.map((p) => ({ pid: p.pluginId, id: p.id, title: p.title, icon: p.icon || '' })) })
K.panelOpen = (pid, id, vid) => {
  const p = panels.find((x) => x.pluginId === pid && x.id === id); if (!p) return
  const el = makeView(vid, { key: vid, slot: 'panel', mid: id, pid })
  try { views.get(vid).cleanup = p.render(el, { close: () => post({ t: 'panelClose', vid }) }) } catch (e) { console.error(e) }
  flush(vid)
}

/* ---------------------------------------------------------------------------------------- plugins */
const live = new Map()
const setError = (id, m) => post({ t: 'error', id, msg: m || null })
function guard(id, what, fn) {
  return function () {
    try {
      const r = fn.apply(this, arguments)
      if (r && typeof r.then === 'function') r.catch((e) => { console.error('[plugin ' + id + '] ' + what, e); setError(id, what + ': ' + msg(e)) })
      return r
    } catch (e) { console.error('[plugin ' + id + '] ' + what, e); setError(id, what + ': ' + msg(e)); return undefined }
  }
}
function h(tag, props) {
  const el = document.createElement(tag)
  for (const k of Object.keys(props || {})) {
    const v = props[k]
    if (v == null || v === false) continue
    if (k === 'class' || k === 'className') el.className = String(v)
    else if (k === 'style') { if (typeof v === 'string') el.setAttribute('style', v); else Object.assign(el.style, v) }
    else if (k.indexOf('on') === 0 && typeof v === 'function') el.addEventListener(k.slice(2).toLowerCase(), v)
    else if (k === 'text') el.textContent = String(v)
    else if (k === 'value') el.value = String(v)
    else el.setAttribute(k, v === true ? '' : String(v))
  }
  const kids = Array.prototype.slice.call(arguments, 2)
  const flat = (a) => a.reduce((r, x) => r.concat(Array.isArray(x) ? flat(x) : [x]), [])
  for (const c of flat(kids)) if (c != null && c !== false) el.append(c instanceof Node ? c : document.createTextNode(String(c)))
  return el
}

function buildApi(id, L) {
  const own = (what, fn) => guard(id, what, fn)
  const cleanup = (fn) => { L.cleanups.push(fn) }
  const m = L.manifest

  const settings = {
    get: (key) => (key in L.values ? L.values[key] : L.defs[key]),
    all: () => { const o = {}; for (const k of Object.keys(L.defs)) o[k] = settings.get(k); return o },
    set: (key, value) => { L.values[key] = clone(value); post({ t: 'setting', id, key, value: clone(value) }) },
    onChange: (cb) => { const f = own('settings.onChange', cb); L.settingListeners.add(f); return () => L.settingListeners.delete(f) },
  }
  const storage = {
    get: (k, fb) => (k in L.storage ? clone(L.storage[k]) : fb),
    set: (k, v) => { L.storage[k] = clone(v); post({ t: 'store', id, key: k, value: clone(v) }) },
    remove: (k) => { delete L.storage[k]; post({ t: 'store', id, key: k, value: null, remove: true }) },
  }
  // Theme variables (--bg --surface --surface-2 --line --fg --muted --faint --accent) recolour the native app; inject() has no DOM to style here.
  const CSSDEF = { '--bg': '#f4f4f5', '--surface': '#ffffff', '--surface-2': '#f1f1f3', '--line': 'rgba(15,17,20,0.09)', '--fg': '#0d0d0f', '--muted': '#5f6368', '--faint': '#9a9ea5', '--accent': '#10a37f' }
  const cssMine = {}
  const css = {
    getVariable: (name) => { const n = String(name).startsWith('--') ? String(name) : '--' + name; return cssMine[n] || CSSDEF[n] || '' },
    setVariable: (name, value) => {
      const n = String(name).startsWith('--') ? String(name) : '--' + name
      cssMine[n] = String(value); post({ t: 'css', id, name: n, value: String(value) })
      cleanup(() => { delete cssMine[n]; post({ t: 'css', id, name: n, value: null }) })
    },
    setVariables: (vars) => { for (const k of Object.keys(vars || {})) css.setVariable(k, vars[k]) },
    inject: () => () => {},
  }

  const mount = (slot, fn) => {
    if (SLOTS.indexOf(slot) < 0) throw new Error('Unknown slot "' + slot + '". Slots: ' + SLOTS.join(', '))
    const mid = 'm' + (seq++)
    addMount({ mid, pluginId: id, slot, fn: guard(id, 'ui.mount(' + slot + ')', fn) })
    const remove = () => removeMount(mid)
    cleanup(remove)
    return remove
  }
  const toastFn = (text, kind) => post({ t: 'toast', text: String(text), kind: kind || 'info' })
  toastFn.info = (t) => toastFn(t, 'info'); toastFn.success = (t) => toastFn(t, 'success'); toastFn.error = (t) => toastFn(t, 'error')

  const modal = (o) => new Promise((resolve) => {
    o = o || {}
    const mid = 'm' + (seq++), vid = 'modal|' + mid
    const el = makeView(vid, { key: vid, slot: 'modal', mid, pid: id })
    let cl
    const body = o.body == null ? '' : o.body
    try {
      if (typeof body === 'string') el.textContent = body
      else if (body instanceof Node) el.append(body)
      else cl = body(el)
    } catch (e) { console.error(e); el.textContent = 'This plugin could not show its window.' }
    views.get(vid).cleanup = cl
    const actions = o.actions || [{ label: 'OK', value: true, primary: true }]
    const dv = o.dismissValue === undefined ? null : o.dismissValue
    const close = (v) => { if (!modals.delete(mid)) return; closeView(vid); post({ t: 'modalClose', mid }); resolve(v) }
    modals.set(mid, { close, actions, dv })
    cleanup(() => close(dv))
    post({ t: 'modal', mid, vid, pid: id, title: o.title || '', actions: actions.map((a) => ({ label: String(a.label), primary: !!a.primary, danger: !!a.danger })) })
    flush(vid)
  })
  const ui = {
    toast: toastFn,
    modal,
    confirm: (text, o) => { o = o || {}; return modal({ title: o.title, body: text, dismissValue: false, actions: [{ label: o.cancelLabel || 'Cancel', value: false }, { label: o.confirmLabel || 'OK', value: true, primary: true, danger: o.danger }] }) },
    prompt: (text, o) => {
      o = o || {}
      let value = o.default || ''
      return modal({
        title: o.title, dismissValue: null,
        body: (el) => { el.append(h('p', { class: 'kp-muted' }, text)); const input = h('input', { class: 'kp-input', placeholder: o.placeholder || '' }); input.value = value; input.addEventListener('input', () => { value = input.value }); el.append(input) },
        actions: [{ label: 'Cancel', value: null }, { label: 'OK', primary: true, value: '__submit__' }],
      }).then((v) => (v === '__submit__' ? value : null))
    },
    notify: async (title, body) => { toastFn(body ? title + ': ' + body : String(title), 'info'); return false },
    mount,
    registerPanel: (def) => {
      if (!def || !/^[\w-]{1,40}$/.test(def.id) || typeof def.render !== 'function') throw new Error('A panel needs an id, a title and a render(el) function.')
      for (let i = panels.length - 1; i >= 0; i--) if (panels[i].pluginId === id && panels[i].id === def.id) panels.splice(i, 1)
      const p = { pluginId: id, id: def.id, title: String(def.title || def.id), icon: def.icon, render: guard(id, 'panel ' + def.id, def.render) }
      panels.push(p); postPanels()
      const remove = () => { const i = panels.indexOf(p); if (i >= 0) { panels.splice(i, 1); postPanels() } }
      cleanup(remove)
      return remove
    },
    openPanel: (panelId) => {
      if (!panels.some((x) => x.pluginId === id && x.id === panelId)) throw new Error('No panel "' + panelId + '" is registered.')
      post({ t: 'openPanel', pid: id, id: panelId }); return true
    },
    h,
    addButton: (o) => mount(o.slot || 'composer.toolbar', (el, ctx) => {
      const b = h('button', { class: 'kp-btn', type: 'button', title: o.title || o.label || '' })
      if (o.icon) { const i = h('span', { class: 'kp-icon' }); if (o.icon.trim().indexOf('<') === 0) i.innerHTML = o.icon; else i.textContent = o.icon; b.append(i) }
      if (o.label) b.append(h('span', null, o.label))
      b.addEventListener('click', guard(id, 'button click', () => o.onClick(ctx.data)))
      el.append(b)
    }),
  }

  const allowed = (perm) => ((L.permissions || m.permissions || []).indexOf(perm) >= 0)
  const need = (perm, what) => { if (!allowed(perm)) throw new Error('This plugin did not ask for the "' + perm + '" permission, so it cannot ' + what + '. Add "' + perm + '" to its permissions.') }
  const ai = {
    ask: async (prompt, o) => { need('ai', 'use your AI models'); o = o || {}; return call('ai.ask', { prompt: String(prompt), system: o.system, providerId: o.providerId, model: o.model }) },
    models: () => clone(K.ctx.models),
  }
  const chat = {
    current: () => clone(K.ctx.chat),
    send: (text) => { need('chat', 'send messages'); return call('chat.send', { text: String(text) }) },
    setInput: (text) => post({ t: 'setInput', text: String(text) }),
  }
  const on = (event, cb) => {
    const f = own('on(' + event + ')', cb)
    const set = L.events.get(event) || new Set(); set.add(f); L.events.set(event, set)
    return () => set.delete(f)
  }
  const postHooks = () => post({ t: 'hooks', id, n: L.beforeSend.size })
  const hooks = { beforeSend: (fn) => { const f = guard(id, 'hooks.beforeSend', fn); L.beforeSend.add(f); postHooks(); return () => { L.beforeSend.delete(f); postHooks() } } }

  const postTools = () => post({ t: 'tools', id, list: Array.from(L.tools.values()).map((t) => ({ name: t.name, description: t.description, parameters: t.parameters || { type: 'object', properties: {}, additionalProperties: false } })) })
  const tools = {
    register: (def) => {
      if (!def || !TOOL.test(def.name) || typeof def.run !== 'function') throw new Error('A tool needs a name (lowercase, numbers, underscores), a description and a run function.')
      L.tools.set(def.name, def); postTools()
      return () => { L.tools.delete(def.name); postTools() }
    },
    list: () => Array.from(L.tools.keys()),
  }
  for (const t of m.tools || []) L.tools.set(t.name, t)
  postTools()

  return Object.freeze({
    apiVersion: API_VERSION, plugin: { id, name: m.name, version: String(m.version == null ? '1.0.0' : m.version) },
    settings, storage, css, ui, ai, chat, on, hooks, tools, cleanup,
    app: { theme: () => K.ctx.theme },
    log: function () { console.log.apply(console, ['[plugin ' + id + ']'].concat(Array.prototype.slice.call(arguments))) },
  })
}

K.activate = async (rec) => {
  K.deactivate(rec.id)
  let manifest
  try { manifest = parseManifest(rec.source) } catch (e) { setError(rec.id, msg(e)); return }
  setError(rec.id, null)
  const defs = {}
  for (const s of manifest.settings || []) defs[s.key] = s.default
  const L = { manifest, source: rec.source, cleanups: [], tools: new Map(), settingListeners: new Set(), events: new Map(), beforeSend: new Set(), values: clone(rec.values) || {}, defs, storage: clone(rec.storage) || {}, permissions: rec.permissions }
  live.set(rec.id, L)
  post({ t: 'running', id: rec.id, on: true })
  try {
    const api = buildApi(rec.id, L)
    const res = manifest.activate ? await manifest.activate(api) : undefined
    if (typeof res === 'function') L.cleanups.push(res)
  } catch (e) {
    console.error('[plugin ' + rec.id + '] activate failed', e)
    setError(rec.id, 'activate failed: ' + msg(e))
    K.deactivate(rec.id, true)
  }
}
K.deactivate = (id, keepError) => {
  const L = live.get(id)
  if (L) for (const c of L.cleanups.slice().reverse()) { try { c() } catch (e) { console.error(e) } }
  live.delete(id)
  for (let i = panels.length - 1; i >= 0; i--) if (panels[i].pluginId === id) panels.splice(i, 1)
  for (let i = mounts.length - 1; i >= 0; i--) if (mounts[i].pluginId === id) removeMount(mounts[i].mid)
  postPanels()
  post({ t: 'tools', id, list: [] }); post({ t: 'hooks', id, n: 0 }); post({ t: 'running', id, on: false })
  if (!keepError) setError(id, null)
}
K.setValues = (id, values) => {
  const L = live.get(id); if (!L) return
  const before = L.values; L.values = clone(values) || {}
  const keys = new Set(Object.keys(before).concat(Object.keys(L.values)))
  for (const k of keys) if (JSON.stringify(before[k]) !== JSON.stringify(L.values[k])) for (const cb of Array.from(L.settingListeners)) cb(k, k in L.values ? L.values[k] : L.defs[k])
}
K.emit = (event, payload) => { for (const L of live.values()) for (const cb of Array.from(L.events.get(event) || [])) cb(payload) }
K.beforeSend = async (text) => {
  let t = text
  for (const L of live.values()) for (const f of Array.from(L.beforeSend)) {
    const r = await Promise.race([Promise.resolve(f(t)), new Promise((res) => setTimeout(() => res(t), 8000))])
    if (r === null || r === false) return { cancel: true }
    if (typeof r === 'string') t = r
  }
  return { text: t }
}
K.runTool = async (id, name, args, chatId) => {
  const L = live.get(id); const t = L && L.tools.get(name)
  if (!t) throw new Error('Unknown plugin tool: ' + name)
  try {
    const ctrl = new AbortController()
    const to = new Promise((_, rej) => setTimeout(() => { ctrl.abort(); rej(new Error('The tool took too long.')) }, 90000))
    const r = await Promise.race([Promise.resolve(t.run(args || {}, { signal: ctrl.signal, chatId })), to])
    const out = typeof r === 'string' ? r : r && typeof r === 'object' && typeof r.output === 'string' ? r.output : JSON.stringify(r === undefined ? null : r)
    return out.length > 20000 ? out.slice(0, 20000) + '\n…[truncated]' : out
  } catch (e) { setError(id, 'tool ' + name + ': ' + msg(e)); throw e }
}
post({ t: 'ready' })
})()
</script></body></html>
"""#
}
