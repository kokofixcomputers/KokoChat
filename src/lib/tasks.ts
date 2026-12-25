/**
 * Tasks: a full page of topics, each an ordinary chat (so markdown, tool cards, uploads and artifacts all work), plus work
 * that repeats on a schedule. A scheduled run is just a message sent to its topic while nobody is watching.
 */
import { useStore } from '../store'
import type { Chat, Message, ScheduledTask, TaskSchedule } from '../types'
import type { ToolDef } from './tools'
import { uid } from './utils'

/* ------------------------------------ which chats ------------------------------------ */
const chat = (id?: string) => (id ? useStore.getState().chats.find((c) => c.id === id) : undefined)
/** A topic, or a helper a topic started. */
export const isTopicChat = (id?: string) => { const c = chat(id); return !!c && (!!c.topic || !!chat(c.sub?.parentId)?.topic) }

/** Topic chats whose current reply was started by the schedule, so nothing may stop to ask the user. */
export const unattendedRuns = new Set<string>()

/* -------------------------------------- schedules -------------------------------------- */
const ALL = [0, 1, 2, 3, 4, 5, 6]
const hm = (t: string) => { const [h, m] = t.split(':').map(Number); return { h: h || 0, m: m || 0 } }

/** The next time it will run, or null (paused, or a one-off that has already run). */
export function nextRun(t: ScheduledTask, now = Date.now()): number | null {
  if (!t.enabled) return null
  const s = t.schedule
  if (s.kind === 'once') return t.lastRunAt ? null : s.at
  if (s.kind === 'interval') return (t.lastRunAt ?? t.createdAt) + s.hours * 3600e3
  const { h, m } = hm(s.time)
  const days = s.days.length ? s.days : ALL
  for (let i = 0; i < 9; i++) {
    const d = new Date(now); d.setDate(d.getDate() + i); d.setHours(h, m, 0, 0)
    if (d.getTime() > now && days.includes(d.getDay())) return d.getTime()
  }
  return null
}

/** Due now. A time missed while the app was closed runs once, when it opens again. */
export function isDue(t: ScheduledTask, now = Date.now()): boolean {
  if (!t.enabled) return false
  const s = t.schedule
  if (s.kind === 'once') return !t.lastRunAt && now >= s.at
  if (s.kind === 'interval') return now >= (t.lastRunAt ?? t.createdAt) + s.hours * 3600e3
  const { h, m } = hm(s.time)
  const days = s.days.length ? s.days : ALL
  for (let i = 0; i < 8; i++) {
    const d = new Date(now); d.setDate(d.getDate() - i); d.setHours(h, m, 0, 0)
    if (d.getTime() <= now && days.includes(d.getDay())) return d.getTime() > Math.max(t.lastRunAt ?? 0, t.createdAt)
  }
  return false
}

const clock = (h: number, m: number) => new Date(2000, 0, 1, h, m).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
export const whenLabel = (ms: number) => {
  const d = new Date(ms), today = new Date(), tm = d.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
  if (d.toDateString() === today.toDateString()) return `today ${tm}`
  if (d.toDateString() === new Date(today.getTime() + 864e5).toDateString()) return `tomorrow ${tm}`
  return `${d.toLocaleDateString([], { weekday: 'short', month: 'short', day: 'numeric' })} ${tm}`
}
export function describeSchedule(s: TaskSchedule): string {
  if (s.kind === 'once') return `Once, ${whenLabel(s.at)}`
  if (s.kind === 'interval') return s.hours === 1 ? 'Every hour' : `Every ${s.hours} hours`
  const { h, m } = hm(s.time)
  const d = s.days.length ? s.days : ALL
  const days = d.length === 7 ? 'Every day' : d.length === 5 && !d.includes(0) && !d.includes(6) ? 'Weekdays' : d.length === 2 && d.includes(0) && d.includes(6) ? 'Weekends' : d.map((x) => ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'][x]).join(', ')
  return `${days} at ${clock(h, m)}`
}

/* ---------------------------------------- device --------------------------------------- */
/** Tasks sync between devices, but only the one that made (or took over) a task runs it, or it would run everywhere. */
export function deviceId(): string {
  try {
    let id = localStorage.getItem('koko:device')
    if (!id) localStorage.setItem('koko:device', (id = uid()))
    return id
  } catch { return 'this-device' }
}

/* ---------------------------------------- running -------------------------------------- */
const lastText = (m?: Message) => (m?.blocks ?? []).filter((b) => b.type === 'text').map((b: any) => b.text as string).join('\n\n').trim()

export async function runTask(id: string): Promise<void> {
  const st = useStore.getState()
  const task = st.tasks.find((t) => t.id === id)
  if (!task || st.streaming[task.topicId]) return // busy: it stays due and is tried again shortly
  if (!st.chats.some((c) => c.id === task.topicId)) { st.deleteTask(id); return }
  st.patchTask(id, { lastRunAt: Date.now(), lastStatus: 'running' })
  unattendedRuns.add(task.topicId)
  try {
    await st.send(task.instruction, [], undefined, undefined, task.topicId, false, { sched: { id: task.id, title: task.title } })
  } finally {
    unattendedRuns.delete(task.topicId)
  }
  const after = useStore.getState()
  const reply = after.chats.find((c) => c.id === task.topicId)?.messages.at(-1)
  const ok = reply?.role === 'assistant' && reply.status === 'done'
  after.patchTask(id, { lastStatus: ok ? 'done' : 'error', ...(task.schedule.kind === 'once' ? { enabled: false } : {}) })
  if (!(after.tasksOpen && after.activeId === task.topicId)) after.markTopic(task.topicId, true)
  postNotice(task, ok ? lastText(reply) : reply?.error ?? 'The run did not finish.', ok)
}

/** Home hears about every finished run, so it is the one place to look. */
function postNotice(task: ScheduledTask, text: string, ok: boolean) {
  const st = useStore.getState()
  const home = st.chats.find((c) => c.topic?.home)
  if (!home || home.id === task.topicId || st.streaming[home.id]) return
  const first = text.replace(/[#*_`>[\]]/g, '').split('\n').map((l) => l.trim()).find(Boolean) ?? (ok ? 'Done.' : 'It failed.')
  const m: Message = { id: uid(), role: 'assistant', createdAt: Date.now(), status: 'done', blocks: [], notice: { topicId: task.topicId, title: task.title, text: first.slice(0, 280), ok } }
  useStore.setState((s) => ({ chats: s.chats.map((c) => (c.id === home.id ? { ...c, updatedAt: Date.now(), messages: [...c.messages, m] } : c)) }))
  if (!(st.tasksOpen && st.activeId === home.id)) st.markTopic(home.id, true)
}

let queue: Promise<void> = Promise.resolve()
const queued = new Set<string>()
/** Run whatever is due, one at a time. Safe to call often. */
export function checkDue() {
  const here = deviceId()
  for (const t of useStore.getState().tasks) {
    if (t.device !== here || !isDue(t) || queued.has(t.id)) continue
    queued.add(t.id)
    queue = queue.then(() => runTask(t.id)).catch(() => {}).finally(() => queued.delete(t.id))
  }
}

let started = false
/** Start the scheduler (once). Tasks run while Koko is open. */
export function startScheduler() {
  if (started) return
  started = true
  useStore.setState((s) => ({ tasks: s.tasks.map((t) => (t.lastStatus === 'running' ? { ...t, lastStatus: 'error' as const } : t)) }))
  setTimeout(checkDue, 4000)
  setInterval(checkDue, 30_000)
  document.addEventListener('visibilitychange', () => { if (!document.hidden) checkDue() })
}

/* ----------------------------------------- tools --------------------------------------- */
const obj = (properties: Record<string, unknown>, required: string[] = []) => ({ type: 'object', properties, required, additionalProperties: false })

export const TASK_TOOLS: ToolDef[] = [
  {
    name: 'schedule_task',
    description: 'Make something happen later or repeatedly in this topic, for example "send me the weather every morning" or "update the dashboard every day". At each run you receive the instruction as a new message here and do it on your own. Pass id to change an existing one.',
    parameters: obj({
      id: { type: 'string', description: 'Only to change an existing task.' },
      title: { type: 'string', description: 'Short name, 2 to 5 words.' },
      instruction: { type: 'string', description: 'What to do at each run, complete on its own: include places, names, preferences and the ids of artifacts to update.' },
      repeat: { type: 'string', enum: ['daily', 'interval', 'once'], description: 'daily: at a time of day on chosen days. interval: every N hours. once: a single time.' },
      time: { type: 'string', description: 'For daily: local time "HH:MM", 24 hour. "Every morning" means 08:00 unless they say otherwise.' },
      days: { type: 'array', items: { type: 'number' }, description: 'For daily: days of the week, 0 = Sunday. Leave out for every day.' },
      every_hours: { type: 'number', description: 'For interval.' },
      at: { type: 'string', description: 'For once: local date and time "YYYY-MM-DDTHH:MM".' },
    }, ['title', 'instruction', 'repeat']),
  },
  { name: 'list_scheduled_tasks', description: 'List the scheduled tasks of every topic, with their ids.', parameters: obj({}) },
  { name: 'cancel_scheduled_task', description: 'Remove a scheduled task by id.', parameters: obj({ id: { type: 'string' } }, ['id']) },
]
const NAMES = new Set(TASK_TOOLS.map((t) => t.name))
export const isTaskTool = (n: string) => NAMES.has(n)

export function scheduleFrom(a: Record<string, any>): TaskSchedule {
  if (a.repeat === 'interval') {
    const hours = Math.round(Number(a.every_hours))
    if (!(hours >= 1 && hours <= 720)) throw new Error('every_hours must be between 1 and 720.')
    return { kind: 'interval', hours }
  }
  if (a.repeat === 'once') {
    const at = new Date(String(a.at ?? '')).getTime()
    if (!Number.isFinite(at) || at < Date.now() - 60_000) throw new Error('at must be a future local date and time, "YYYY-MM-DDTHH:MM".')
    return { kind: 'once', at }
  }
  if (a.repeat !== 'daily') throw new Error('repeat must be daily, interval or once.')
  const time = /^([01]?\d|2[0-3]):[0-5]\d$/.test(String(a.time ?? '')) ? String(a.time).padStart(5, '0') : null
  if (!time) throw new Error('time must be "HH:MM", 24 hour.')
  const days = [...new Set<number>((Array.isArray(a.days) ? a.days : []).map(Number).filter((d: number) => Number.isInteger(d) && d >= 0 && d <= 6))].sort()
  return { kind: 'daily', time, days: days.length ? days : ALL }
}

export async function runTaskTool(name: string, a: Record<string, any>, chatId: string): Promise<{ output: string }> {
  const st = useStore.getState()
  const me = st.chats.find((c) => c.id === chatId)
  const topicId = me?.sub?.parentId ?? chatId
  if (name === 'list_scheduled_tasks') {
    const rows = st.tasks.map((t) => `${t.id}: "${t.title}" (${describeSchedule(t.schedule)}${t.enabled ? '' : ', paused'}) in topic "${st.chats.find((c) => c.id === t.topicId)?.title ?? '?'}": ${t.instruction.slice(0, 160)}`)
    return { output: rows.join('\n') || 'No scheduled tasks.' }
  }
  if (name === 'cancel_scheduled_task') {
    const t = st.tasks.find((x) => x.id === String(a.id))
    if (!t) throw new Error('No task with that id. Call list_scheduled_tasks.')
    st.deleteTask(t.id)
    return { output: `Cancelled "${t.title}".` }
  }
  if (unattendedRuns.has(topicId)) throw new Error('A scheduled run cannot create or change schedules. Say what you would change in your report.')
  const title = String(a.title ?? '').trim().slice(0, 80), instruction = String(a.instruction ?? '').trim()
  if (!title || !instruction) throw new Error('title and instruction are required.')
  const schedule = scheduleFrom(a)
  const old = a.id ? st.tasks.find((x) => x.id === String(a.id)) : undefined
  if (a.id && !old) throw new Error('No task with that id. Call list_scheduled_tasks.')
  if (old) st.patchTask(old.id, { title, instruction, schedule, enabled: true, lastRunAt: undefined, createdAt: Date.now() })
  const id = old?.id ?? st.addTask({ topicId, title, instruction, schedule })
  const next = nextRun(useStore.getState().tasks.find((t) => t.id === id)!)
  return { output: `${old ? 'Updated' : 'Scheduled'} "${title}" (id ${id}): ${describeSchedule(schedule)}.${next ? ` Next run ${whenLabel(next)}.` : ''} It runs while Koko is open; a missed time runs when it is next opened. Tell the user that plainly in a sentence.` }
}

/* ---------------------------------------- prompt --------------------------------------- */
export function topicPrompt(c: Chat): string {
  const st = useStore.getState()
  const topic = c.sub ? st.chats.find((x) => x.id === c.sub!.parentId) ?? c : c
  const arts = new Map<string, { title: string; kind: string }>()
  for (const m of topic.messages) for (const a of m.artifacts ?? []) if (a.kind !== 'image' && a.kind !== 'video') arts.set(a.id, { title: a.title, kind: a.kind })
  const mine = st.tasks.filter((t) => t.topicId === topic.id)
  const home = topic.topic?.home
  const elsewhere = home ? st.tasks.filter((t) => t.topicId !== topic.id).map((t) => `- "${t.title}" (${describeSchedule(t.schedule)}) in "${st.chats.find((x) => x.id === t.topicId)?.title ?? '?'}"`) : []
  const now = new Date()
  return [
    c.sub
      ? `You are a helper named "${c.sub.name}", started to do one job for the topic "${topic.title}". Do it completely on your own, then finish with a concise report of what you found or made.`
      : `You are Koko, getting tasks done for the user in ${home ? 'Home, their general thread' : `the topic "${topic.title}"`}. Local time: ${now.toLocaleString()} (${Intl.DateTimeFormat().resolvedOptions().timeZone}).`,
    `How to work on anything that takes more than one step:
1. Start by calling todo_write with your plan.
2. Do the work: search and read the web, use tools, start helpers with spawn_agent when parts are independent. Keep the list current as you go.
3. Finish with a report: the answer or outcome first, then what matters, short headings or bullets, with sources cited as [n]. Put anything substantial (a page, dashboard, chart, document) in an artifact and summarise it in the report instead of pasting it.
A simple question or a short chat needs no list and no report: just answer.`,
    window.koko?.browser ? `You also have a real browser in the side panel (browser_open, browser_read, browser_click and the rest) for pages that need one: ones built by scripts, or that you have to move through. web_search and read_url are quicker for plain reading. Never enter passwords or payment details, and do nothing irreversible on a website unless asked.${unattendedRuns.has(topic.id) ? ' In this scheduled run you can only look, and only at sites allowed before.' : ''}` : '',
    `Artifacts stay with the topic. To change one, such as updating a dashboard with new figures, call read_artifact if you need to see it and then edit_artifact with small exact replacements. Do not recreate it with create_artifact unless the user wants it redesigned. When you first build something that will be updated later, keep its data in one clearly marked block (for example a JSON object in a <script> tag) so later runs only have to edit that block.`,
    arts.size ? `Artifacts in this topic:\n${[...arts].map(([id, a]) => `- id ${id}: "${a.title}" (${a.kind})`).join('\n')}` : '',
    c.sub ? '' : `When the user asks for something every day, week, hour or at a later time, use schedule_task. If they would expect to see it now too, also do it once now.`,
    mine.length ? `Scheduled here:\n${mine.map((t) => `- id ${t.id}: "${t.title}", ${describeSchedule(t.schedule)}${t.enabled ? '' : ' (paused)'}`).join('\n')}` : '',
    elsewhere.length ? `Scheduled in other topics:\n${elsewhere.join('\n')}` : '',
    unattendedRuns.has(topic.id) ? 'This message was sent by the schedule. Nobody is watching: never ask questions or wait for input. Lead with what is new or changed since the last run, and if nothing is, say so in one line.' : '',
  ].filter(Boolean).join('\n\n')
}
