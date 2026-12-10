import { useCallback, useEffect, useState } from 'react'
import { Check, CircleAlert, Loader2 } from 'lucide-react'
import { useStore } from '../store'
import { koko } from '../lib/desktop'
import { appControlAvailable } from '../lib/appControl'
import { Toggle } from './ui'

/** Switch for letting the assistant operate other apps on this Mac, with the two system permissions it needs. */
export function AppControlSettings() {
  const on = useStore((s) => !!s.settings.appControl)
  const setSettings = useStore((s) => s.setSettings)
  const [st, setSt] = useState<{ accessibility: boolean; screenRecording: boolean } | null>(null)
  const [busy, setBusy] = useState(false)
  const check = useCallback(async () => {
    const r = await koko()?.app?.('status')
    if (r?.ok) setSt(r.data)
  }, [])
  useEffect(() => { if (on) void check() }, [on, check])
  useEffect(() => { // coming back from System Settings
    if (!on) return
    window.addEventListener('focus', check)
    return () => window.removeEventListener('focus', check)
  }, [on, check])
  if (!appControlAvailable()) return null
  const ask = async () => { setBusy(true); const r = await koko()?.app?.('request'); if (r?.ok) setSt(r.data); setBusy(false) }
  const row = (ok: boolean | undefined, label: string) => <div className="flex items-center gap-2 text-xs">{ok ? <Check size={13} strokeWidth={3} className="text-accent" /> : <CircleAlert size={13} className="text-amber-500" />}<span className={ok ? 'text-muted' : ''}>{label}: {ok ? 'allowed' : 'not allowed yet'}</span></div>
  return (
    <section className="flex flex-col gap-3 rounded-2xl border border-line bg-surface/50 p-4">
      <div className="flex items-center justify-between gap-3">
        <div>
          <div className="text-sm font-medium">Let the assistant use other apps</div>
          <div className="text-xs text-muted">In chats and Code sessions it can ask to look at and operate one app at a time: take screenshots, click with its own cursor, type and press shortcuts. It works even while the app is behind other windows, and your mouse and keyboard stay yours. You are asked before each app, once per chat.</div>
        </div>
        <Toggle on={on} onChange={(b) => setSettings({ appControl: b })} />
      </div>
      {on && (
        <>
          <ul className="list-disc space-y-1 pl-5 text-xs leading-relaxed text-muted">
            <li>Never allowed: Koko itself, terminals, password managers and System Settings. Web browsers and code editors can only be looked at.</li>
            <li>What an app shows on screen is sent to the AI provider you chose, like anything else in a chat.</li>
            <li>Some apps ignore input while they are in the background. Everything else stays under your control: Stop ends it at once.</li>
          </ul>
          <div className="flex flex-col gap-1.5 rounded-xl bg-fg/4 p-3">
            {row(st?.screenRecording, 'Screen & System Audio Recording')}
            {row(st?.accessibility, 'Accessibility')}
            {st && !(st.screenRecording && st.accessibility) && (
              <div className="mt-1 flex flex-wrap items-center gap-2">
                <button onClick={ask} disabled={busy} className="flex h-8 items-center gap-1.5 rounded-full bg-fg px-3.5 text-[13px] font-medium text-bg active:scale-95 disabled:opacity-50">{busy && <Loader2 size={13} className="spin" />}Ask macOS for access</button>
                <span className="text-xs text-muted">Then switch Koko on in System Settings → Privacy &amp; Security. If you rebuilt or reinstalled Koko, switch it off and on again there.</span>
              </div>
            )}
          </div>
        </>
      )}
    </section>
  )
}
