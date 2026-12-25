import { useState } from 'react'
import { CalendarClock, Check, ChevronRight, CircleAlert, Clock, Loader2 } from 'lucide-react'
import { useStore } from '../store'
import type { Block, Message } from '../types'
import { describeSchedule } from '../lib/tasks'
import { cn } from '../lib/utils'

/** The message the schedule sent: a small marker, with the instruction a click away. */
export function ScheduledNote({ m }: { m: Message }) {
  const [open, setOpen] = useState(false)
  return (
    <div className="anim-fade-up flex flex-col items-center gap-2">
      <div className="flex w-full items-center gap-3 text-xs text-faint">
        <span className="h-px flex-1 bg-line" />
        <button onClick={() => setOpen(!open)} className="glass flex items-center gap-2 rounded-full px-3.5 py-1.5 text-[12.5px] text-muted transition hover:text-fg">
          <Clock size={13} className="text-accent" /><span className="font-medium">{m.sched!.title}</span>
          <span className="text-faint">{new Date(m.createdAt).toLocaleString([], { weekday: 'short', hour: 'numeric', minute: '2-digit' })}</span>
          <ChevronRight size={12} className={cn('transition-transform', open && 'rotate-90')} />
        </button>
        <span className="h-px flex-1 bg-line" />
      </div>
      {open && <p className="anim-pop max-w-xl whitespace-pre-wrap rounded-2xl border border-line bg-surface-2/50 px-4 py-3 text-[13px] text-muted">{m.text}</p>}
    </div>
  )
}

/** In Home: a run finished in one of the topics. */
export function NoticeCard({ m }: { m: Message }) {
  const n = m.notice!
  const topic = useStore((s) => s.chats.find((c) => c.id === n.topicId)?.title)
  return (
    <button onClick={() => useStore.getState().openTasks(n.topicId)} disabled={!topic} className="glass anim-fade-up group flex w-full max-w-2xl items-start gap-3 rounded-3xl p-4 text-left transition hover:-translate-y-px disabled:opacity-60">
      <span className={cn('grid h-9 w-9 shrink-0 place-items-center rounded-xl', n.ok ? 'bg-accent-soft text-accent' : 'bg-danger/10 text-danger')}>{n.ok ? <Check size={17} strokeWidth={3} /> : <CircleAlert size={17} />}</span>
      <span className="min-w-0 flex-1">
        <span className="flex items-baseline gap-2"><span className="truncate text-sm font-semibold">{n.title}</span><span className="shrink-0 text-xs text-faint">{topic ?? 'deleted topic'} · {new Date(m.createdAt).toLocaleString([], { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' })}</span></span>
        <span className="mt-0.5 line-clamp-2 text-[13px] text-muted">{n.text}</span>
      </span>
      <ChevronRight size={16} className="mt-2.5 shrink-0 text-faint transition group-hover:translate-x-0.5" />
    </button>
  )
}

/** What schedule_task made, with a way to pause it. */
export function ScheduleCard({ block }: { block: Extract<Block, { type: 'tool' }> }) {
  const id = /\(id ([\w-]+)\)/.exec(block.result ?? '')?.[1]
  const task = useStore((s) => s.tasks.find((t) => t.id === id))
  const patch = useStore((s) => s.patchTask)
  if (block.status === 'running') return <div className="flex w-fit items-center gap-2 text-[13px] text-muted"><Loader2 size={14} className="spin text-accent" /><span className="shimmer">Scheduling…</span></div>
  if (block.status === 'error') return <div className="flex items-start gap-2 text-[13px] text-danger"><CircleAlert size={14} className="mt-0.5 shrink-0" />{block.result}</div>
  if (!task) return <div className="w-fit rounded-full border border-line px-3.5 py-1.5 text-[13px] text-faint">Schedule removed</div>
  return (
    <div className="glass anim-fade-up flex w-full max-w-md items-center gap-3 rounded-2xl p-2.5 pr-3">
      <span className="grid h-11 w-11 shrink-0 place-items-center rounded-xl bg-accent-soft text-accent"><CalendarClock size={18} /></span>
      <span className="min-w-0 flex-1"><span className="block truncate text-sm font-medium">{task.title}</span><span className="block truncate text-xs text-muted">{describeSchedule(task.schedule)}{task.enabled ? '' : ' · paused'}</span></span>
      <button onClick={() => patch(task.id, { enabled: !task.enabled })} className="rounded-full bg-fg/6 px-3 py-1.5 text-xs font-medium hover:bg-fg/10">{task.enabled ? 'Pause' : 'Resume'}</button>
    </div>
  )
}
