import { Brain, Eye, Wrench, ScrollText } from 'lucide-react'
import { modelBadges, type CapIcon } from '../lib/modelBadges'
import type { ModelInfo, Provider } from '../types'
import { cn } from '../lib/utils'
import { listPrice } from '../lib/pricing'
import { useStore } from '../store'

const ICONS: Record<CapIcon, typeof Brain> = { reasoning: Brain, vision: Eye, tools: Wrench, long: ScrollText }
const usd = (n: number) => '$' + (n >= 10 ? Math.round(n) : n >= 1 ? +n.toFixed(2) : +n.toFixed(3))

/** The small labels beside a model's name in a model list. `compact` keeps only the cost ones, for narrow lists. */
export function ModelBadges({ provider, id, info, compact }: { provider: Pick<Provider, 'preset'> & { baseUrl?: string; models?: ModelInfo[] }; id: string; info?: ModelInfo; compact?: boolean }) {
  const list = modelBadges(provider.preset, id, info ?? provider.models?.find((m) => m.id === id), provider.baseUrl).filter((b) => !compact || b.tone === 'free')
  const overrides = useStore((s) => s.priceOverrides)
  const price = compact ? null : listPrice(id, overrides)
  if (!list.length && !price) return null
  return (
    <span className="flex shrink-0 items-center gap-1">
      {list.map((b) => b.icon ? (() => { const I = ICONS[b.icon!]; return <span key={b.label} title={`${b.label}: ${b.hint}`} aria-label={b.label} className="grid h-[18px] w-[18px] place-items-center rounded-md bg-fg/6 text-muted"><I size={11} strokeWidth={2.2} /></span> })() : <span key={b.label} title={b.hint} className={cn('rounded-md px-1.5 py-px text-[10.5px] font-semibold leading-4', b.tone === 'free' ? 'bg-accent-soft text-accent' : 'bg-fg/6 font-medium text-muted')}>{b.label}</span>)}
      {price && <span title="Price per 1 million tokens: input (what you send) and output (what the model writes)" className="rounded-md bg-fg/6 px-1.5 py-px text-[10.5px] font-medium leading-4 tabular-nums text-muted">{usd(price.in)} in · {usd(price.out)} out</span>}
    </span>
  )
}
