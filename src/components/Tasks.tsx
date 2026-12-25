/** The Tasks page: Home and your topics on the left, the chat in the middle. Each topic is a chat of its own. */
import { useEffect, useMemo, useState } from 'react'
import { ArrowLeft, CalendarClock, Clock, Files, Hash, Home, Loader2, PanelLeft, Pause, Pencil, Play, Plus, Trash2, X } from 'lucide-react'
import { useStore } from '../store'
import { askConfirm } from '../lib/confirm'
import { describeSchedule, deviceId, nextRun, runTask, whenLabel } from '../lib/tasks'
import { kindIcon } from './Blocks'
import { ChatView } from './ChatView'
import { ModelPicker } from './TopBar'
import { IconButton, Popover, Toggle } from './ui'
import { cn } from '../lib/utils'
import type { Artifact, Chat } from '../types'

const mac = () => !!window.koko && window.koko.platform === 'darwin'

function Rail({ onPick, onScheduled }: { onPick: () => void; onScheduled: () => void }) {
  const chats = useStore((s) => s.chats)
  const tasks = useStore((s) => s.tasks)
  const activeId = useStore((s) => s.activeId)
  const streaming = useStore((s) => s.streaming)
  const [edit, setEdit] = useState<string | null>(null)
  const home = chats.find((c) => c.topic?.home)
  const topics = useMemo(() => chats.filter((c) => c.topic && !c.topic.home).sort((a, b) => b.updatedAt - a.updatedAt), [chats])
  const open = (id: string) => { useStore.getState().openTasks(id); onPick() }

  const row = (c: Chat, icon: React.ReactNode, label: string) => {
    const mine = tasks.filter((t) => t.topicId === c.id && t.enabled)
    const next = mine.map((t) => nextRun(t)).filter((n): n is number => !!n).sort((a, b) => a - b)[0]
    return (
      <div key={c.id} className={cn('group flex items-center gap-2.5 rounded-2xl px-3 py-2 transition', c.id === activeId ? 'bg-fg/8' : 'hover:bg-fg/5')}>
        <button onClick={() => open(c.id)} className="flex min-w-0 flex-1 items-center gap-2.5 text-left">
          <span className={cn('grid h-7 w-7 shrink-0 place-items-center rounded-lg', c.id === activeId ? 'bg-accent text-accent-fg' : 'bg-accent-soft text-accent')}>{streaming[c.id] ? <Loader2 size={14} className="spin" /> : icon}</span>
          <span className="min-w-0 flex-1">
            {edit === c.id ? (
              <input autoFocus defaultValue={c.title} onClick={(e) => e.stopPropagation()} onBlur={(e) => { if (e.target.value.trim()) useStore.getState().renameChat(c.id, e.target.value.trim()); setEdit(null) }} onKeyDown={(e) => { if (e.key === 'Enter') e.currentTarget.blur(); if (e.key === 'Escape') setEdit(null) }} className="w-full rounded-lg bg-surface px-1.5 text-sm outline-none ring-1 ring-accent/50" />
            ) : <span className={cn('block truncate text-sm', c.topic?.unread ? 'font-semibold' : 'font-medium')}>{label}</span>}
            {mine.length > 0 && <span className="flex items-center gap-1 truncate text-[11px] text-faint"><Clock size={10} />{next ? `Next ${whenLabel(next)}` : `${mine.length} scheduled`}</span>}
          </span>
          {c.topic?.unread && <span className="h-2 w-2 shrink-0 rounded-full bg-accent" aria-label="New" />}
        </button>
        {!c.topic?.home && (
          <span className="hidden shrink-0 items-center group-hover:flex [@media(hover:none)]:flex">
            <button title="Rename" onClick={() => setEdit(c.id)} className="grid h-6 w-6 place-items-center rounded-full text-faint hover:text-fg"><Pencil size={12} /></button>
            <button title="Delete topic" onClick={async () => { if (await askConfirm(`Delete “${c.title}”, its messages and its scheduled tasks?`)) { tasks.filter((t) => t.topicId === c.id).forEach((t) => useStore.getState().deleteTask(t.id)); useStore.getState().deleteChat(c.id) } }} className="grid h-6 w-6 place-items-center rounded-full text-faint hover:text-danger"><Trash2 size={12} /></button>
          </span>
        )}
      </div>
    )
  }

  return (
    <aside className="glass-strong anim-slide-in-left flex h-full w-full flex-col overflow-hidden rounded-[28px] p-2.5">
      <div className="flex items-center gap-2 pb-3">
        <IconButton title="Back to chats" onClick={() => useStore.getState().closeTasks()}><ArrowLeft size={18} /></IconButton>
        <span className="text-[17px] font-semibold tracking-tight">Tasks</span>
      </div>
      <button onClick={() => { useStore.getState().newTopic(); onPick() }} className="mb-2 flex h-11 items-center gap-2.5 rounded-full bg-fg px-4 text-sm font-medium text-bg transition hover:opacity-90 active:scale-[0.98]"><Plus size={17} />New topic</button>
      <div className="-mx-1 min-h-0 flex-1 space-y-0.5 overflow-y-auto px-1">
        {home && row(home, <Home size={14} />, 'Home')}
        <div className="px-3 pb-1 pt-4 text-xs font-medium text-faint">Topics</div>
        {topics.map((c) => row(c, <Hash size={14} />, c.title))}
        {!topics.length && <p className="px-3 text-xs leading-relaxed text-faint">A topic keeps one subject together: its history, files and schedules.</p>}
      </div>
      <button onClick={onScheduled} className="mt-2 flex h-10 items-center gap-2.5 rounded-full px-3 text-sm text-muted transition hover:bg-fg/5 hover:text-fg"><CalendarClock size={16} /><span className="flex-1 text-left">Scheduled</span><span className="text-xs tabular-nums text-faint">{tasks.length || ''}</span></button>
    </aside>
  )
}

function Scheduled({ onClose }: { onClose: () => void }) {
  const tasks = useStore((s) => s.tasks)
  const chats = useStore((s) => s.chats)
  const streaming = useStore((s) => s.streaming)
  const { patchTask, deleteTask, openTasks } = useStore.getState()
  useEffect(() => { const k = (e: KeyboardEvent) => e.key === 'Escape' && onClose(); window.addEventListener('keydown', k); return () => window.removeEventListener('keydown', k) }, [onClose])
  const here = deviceId()
  return (
    <div className="fixed inset-0 z-[110] grid place-items-center bg-black/30 p-4 backdrop-blur-sm" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <div className="glass-strong anim-pop flex max-h-[86vh] w-full max-w-2xl flex-col overflow-hidden rounded-[28px]">
        <div className="flex items-center justify-between px-6 pb-1 pt-5"><h2 className="text-lg font-semibold tracking-tight">Scheduled</h2><IconButton onClick={onClose}><X size={18} /></IconButton></div>
        <p className="px-6 pb-3 text-xs text-faint">Tasks run while Koko is open. To add or change one, just ask in a topic: “every morning, send me the weather”.</p>
        <div className="min-h-0 space-y-2 overflow-y-auto px-4 pb-5">
          {!tasks.length && <p className="px-2 py-8 text-center text-sm text-muted">Nothing scheduled yet.</p>}
          {tasks.map((t) => {
            const next = nextRun(t), mine = t.device === here
            return (
              <div key={t.id} className="rounded-2xl border border-line bg-surface/60 p-3.5">
                <div className="flex items-start gap-3">
                  <button onClick={() => { openTasks(t.topicId); onClose() }} className="min-w-0 flex-1 text-left">
                    <span className="block truncate text-sm font-medium">{t.title}</span>
                    <span className="block truncate text-xs text-muted">{chats.find((c) => c.id === t.topicId)?.title ?? '?'} · {describeSchedule(t.schedule)}{t.enabled && mine && next ? ` · next ${whenLabel(next)}` : ''}{t.lastStatus === 'error' ? ' · last run failed' : ''}</span>
                  </button>
                  <Toggle on={t.enabled} onChange={(enabled) => patchTask(t.id, { enabled, ...(enabled && t.schedule.kind === 'once' ? { lastRunAt: undefined } : {}) })} />
                  <IconButton className="h-8 w-8" title="Run now" disabled={!!streaming[t.topicId]} onClick={() => { void runTask(t.id); openTasks(t.topicId); onClose() }}>{t.enabled ? <Play size={15} /> : <Pause size={15} />}</IconButton>
                  <IconButton className="h-8 w-8 hover:text-danger" title="Remove" onClick={() => deleteTask(t.id)}><Trash2 size={14} /></IconButton>
                </div>
                <p className="mt-1.5 line-clamp-2 text-xs text-faint">{t.instruction}</p>
                {!mine && <button onClick={() => patchTask(t.id, { device: here })} className="mt-1.5 text-xs font-medium text-accent hover:underline">Runs on another device. Run it here instead</button>}
              </div>
            )
          })}
        </div>
      </div>
    </div>
  )
}

/** Everything made in this topic, newest version of each. */
function TopicFiles({ chat }: { chat: Chat }) {
  const setPanel = useStore((s) => s.setPanel)
  const files = useMemo(() => {
    const map = new Map<string, { a: Artifact; messageId: string; at: number }>()
    for (const m of chat.messages) for (const a of m.artifacts ?? []) if (a.kind !== 'video') map.set(a.id, { a, messageId: m.id, at: m.createdAt })
    return [...map.values()].sort((x, y) => y.at - x.at)
  }, [chat.messages])
  if (!files.length) return null
  return (
    <Popover side="bottom" align="right" panelClassName="w-72" button={(open, toggle) => <button onClick={toggle} className={cn('flex h-10 items-center gap-2 rounded-full px-3 text-sm font-medium transition hover:bg-fg/5', open && 'bg-fg/5')}><Files size={16} className="text-accent" />{files.length}<span className="max-sm:hidden">file{files.length === 1 ? '' : 's'}</span></button>}>
      {(close) => (
        <div className="max-h-80 overflow-y-auto">
          {files.map(({ a, messageId }) => (
            <button key={a.id} onClick={() => { setPanel({ kind: 'artifact', messageId, artifactId: a.id }); close() }} className="flex w-full items-center gap-2.5 rounded-xl px-2.5 py-2 text-left text-sm hover:bg-fg/5">
              <span className="text-accent">{kindIcon(a.kind, 16)}</span><span className="min-w-0 flex-1 truncate">{a.title}</span>{a.version > 1 && <span className="text-xs text-faint">v{a.version}</span>}
            </button>
          ))}
        </div>
      )}
    </Popover>
  )
}

export function Tasks() {
  const chat = useStore((s) => s.chats.find((c) => c.id === s.activeId))
  const [rail, setRail] = useState(() => innerWidth >= 900)
  const [scheduled, setScheduled] = useState(false)
  const count = useStore((s) => s.tasks.filter((t) => t.topicId === chat?.id).length)
  // whatever is on screen has been seen
  useEffect(() => { if (chat?.topic?.unread) useStore.getState().markTopic(chat.id, false) }, [chat])
  useEffect(() => { if (!chat?.topic) useStore.getState().openTasks() }, [chat?.id]) // eslint-disable-line
  if (!chat?.topic) return null
  return (
    <>
      {rail ? (
        <>
          <div className="fixed inset-0 z-40 bg-black/30 backdrop-blur-[2px] lg:hidden" onClick={() => setRail(false)} />
          <div className="fixed inset-y-3 left-3 z-50 w-72 lg:relative lg:inset-auto lg:z-20 lg:shrink-0"><Rail onPick={() => { if (innerWidth < 900) setRail(false) }} onScheduled={() => setScheduled(true)} /></div>
        </>
      ) : null}
      <main className="relative min-w-0 flex-1">
        <div className="pointer-events-none absolute inset-x-0 top-0 z-30 flex justify-center px-3 pt-3">
          <div className="glass-strong pointer-events-auto flex max-w-full items-center gap-1 rounded-full p-1">
            <IconButton title={rail ? 'Hide topics' : 'Show topics'} onClick={() => setRail(!rail)} className={mac() ? '' : undefined}><PanelLeft size={18} /></IconButton>
            <span className="min-w-0 max-w-[14rem] truncate px-1.5 text-sm font-semibold max-sm:hidden">{chat.topic.home ? 'Home' : chat.title}</span>
            <ModelPicker />
            <TopicFiles chat={chat} />
            {count > 0 && <button onClick={() => setScheduled(true)} title="Scheduled tasks" className="flex h-10 items-center gap-1.5 rounded-full px-3 text-sm font-medium transition hover:bg-fg/5"><CalendarClock size={16} className="text-accent" />{count}</button>}
          </div>
        </div>
        <ChatView />
      </main>
      {scheduled && <Scheduled onClose={() => setScheduled(false)} />}
    </>
  )
}
