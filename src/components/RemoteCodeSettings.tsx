import { useEffect, useState } from 'react'
import { Smartphone } from 'lucide-react'
import { Toggle } from './ui'
import { remoteCfg, remoteStatus, saveRemoteCfg } from '../lib/remoteHost'
import { useStore } from '../store'

/** Desktop only: let the iPhone app continue Code sessions that run on this computer. */
export function RemoteCodeSettings() {
  const [, bump] = useState(0)
  useEffect(() => { const f = () => bump((n) => n + 1); window.addEventListener('koko-remote', f); return () => window.removeEventListener('koko-remote', f) }, [])
  const cfg = remoteCfg()
  const st = remoteStatus()
  const sync = useStore((s) => s.sync)
  const signedIn = !!sync.token
  return (
    <section className="flex flex-col gap-3 rounded-2xl border border-line bg-surface/50 p-4">
      <div className="flex items-center gap-3">
        <span className="grid h-9 w-9 place-items-center rounded-xl bg-accent-soft text-accent"><Smartphone size={18} /></span>
        <div className="flex-1">
          <div className="text-sm font-medium">Remote Code mode</div>
          <div className="text-xs text-muted">Continue Code sessions from the KokoChat iPhone app. The terminal, files and git keep running on this computer, so it has to stay on, awake and online with this app open.</div>
        </div>
        <Toggle on={cfg.enabled} onChange={(b) => saveRemoteCfg({ ...cfg, enabled: b })} />
      </div>
      {cfg.enabled && (
        <>
          <label className="flex items-center justify-between gap-3 text-sm">Name on your phone
            <input value={cfg.name} onChange={(e) => saveRemoteCfg({ ...cfg, name: e.target.value.slice(0, 40) })} className="h-9 w-48 rounded-xl border border-line bg-bg px-3 text-sm" />
          </label>
          <p className="text-xs text-muted">
            {!signedIn ? 'Sign in under Sync first: the phone reaches this computer through your sync account.'
              : st.phase === 'online' ? 'Connected. Your phone can see and control Code sessions here.'
              : st.phase === 'error' ? `Not connected: ${st.message}`
              : 'Connecting…'}
          </p>
          {signedIn && !sync.passphrase && <p className="text-xs text-danger">Set an end-to-end encryption passphrase under Sync so commands and code stay private on the way. Without one, anyone who gets into your sync account could run commands here.</p>}
          <p className="text-xs text-muted">The phone can only open folders you already used in Code mode here. Approvals you can see here are also shown on the phone.</p>
        </>
      )}
    </section>
  )
}
