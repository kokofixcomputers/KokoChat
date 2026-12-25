import { useEffect, useRef, useState } from 'react'
import { clampWidth, dragResize } from './lib/resize'
import { useMigrationResult } from './components/Migration'
import { ConfirmHost } from './components/ConfirmHost'
import { MermaidActions } from './lib/mermaidActions'
import { PublishMenu } from './components/PublishMenu'
import { mermaidItem } from './lib/publish'
import { useHydrated, useStore } from './store'
import { Sidebar } from './components/Sidebar'
import { TopBar } from './components/TopBar'
import { ChatView } from './components/ChatView'
import { SettingsModal } from './components/Settings'
import { ArtifactPanel, SourcesPanel } from './components/ArtifactPanel'
import { CommandPalette } from './components/CommandPalette'
import { Toasts } from './components/Toasts'
import { readChatsJson } from './lib/exporter'
import { toast } from './lib/toast'
import { startAutoSync } from './lib/sync'
import { startRemoteHost } from './lib/remoteHost'
import { Onboarding } from './components/Onboarding'
import { SelectionQuote } from './components/SelectionQuote'
import { ShareDialog } from './components/ShareDialog'
import { ProjectDialog } from './components/ProjectDialog'
import { BypassWarning } from './components/CodeUI'
import { isDesktop } from './lib/desktop'
import { TitleBar } from './components/TitleBar'
import { Dock } from './components/Dock'
import { useDock } from './lib/dock'
import { koko } from './lib/desktop'
import { Tasks } from './components/Tasks'
import { PluginModalHost } from './components/PluginSlot'
import { startPlugins } from './lib/plugins'
import { resumeOneMinSignIn } from './lib/oneminAuth'
import { startScheduler } from './lib/tasks'

function useTheme() {
  const theme = useStore((s) => s.settings.theme)
  useEffect(() => {
    const mq = matchMedia('(prefers-color-scheme: dark)')
    const apply = () => document.documentElement.classList.toggle('dark', theme === 'dark' || (theme === 'system' && mq.matches))
    apply()
    mq.addEventListener('change', apply)
    return () => mq.removeEventListener('change', apply)
  }, [theme])
}

const FONTS = {
  inter: '"Inter", ui-sans-serif, system-ui, -apple-system, "Segoe UI", sans-serif',
  system: 'ui-sans-serif, system-ui, -apple-system, "Segoe UI", Roboto, sans-serif',
  serif: '"Iowan Old Style", "Palatino Linotype", Palatino, Georgia, "Times New Roman", serif',
  mono: '"JetBrains Mono", ui-monospace, SFMono-Regular, Menlo, monospace',
} as const

function useAppearance() {
  const a = useStore((s) => s.settings.appearance)
  useEffect(() => {
    const el = document.documentElement
    el.dataset.accent = a.accent
    el.dataset.palette = a.palette
    el.style.setProperty('--tx', String(a.fontScale / 100))
    el.style.setProperty('--app-font', FONTS[a.font] ?? FONTS.inter)
  }, [a])
}

const mermaidActions = (code: string) => <PublishMenu small item={mermaidItem(code)} />

export default function App() {
  const hydrated = useHydrated()
  useTheme()
  useAppearance()
  const tasksOpen = useStore((s) => s.tasksOpen)
  const { sidebarOpen, setSidebar, panel, chats, activeId, newChat, setPanel, importChats } = useStore()
  const [palette, setPalette] = useState(false)
  const importRef = useRef<HTMLInputElement>(null)
  const dockOpen = useDock((s) => s.open)
  const appMode = useStore((s) => s.appMode)
  const activeCwd = useStore((s) => s.chats.find((c) => c.id === s.activeId)?.cwd)
  const [dw, setDw] = useState(() => Number(localStorage.getItem('koko:dockw')) || 520)
  const [sw, setSw] = useState(() => clampWidth(Number(localStorage.getItem('koko:sidew')) || 288, 220, 480))
  const desktop = isDesktop()
  const mac = desktop && koko()?.platform === 'darwin'
  const activePluginTab = useDock((s) => s.tabs.find((t) => t.id === s.active)?.kind === 'plugin')
  // Tasks use the browser too, and a scheduled one may open it while you are in a chat
  const activeBrowserTab = useDock((s) => s.tabs.find((t) => t.id === s.active)?.kind === 'browser')
  const showDock = desktop && dockOpen && (appMode === 'code' || tasksOpen || activePluginTab || activeBrowserTab)
  const [pw, setPw] = useState(() => Number(localStorage.getItem('koko:panelw')) || 640)

  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      const mod = e.metaKey || e.ctrlKey
      if (mod && e.key.toLowerCase() === 'j' && isDesktop() && useStore.getState().appMode === 'code') { e.preventDefault(); void import('./components/Dock').then((m) => m.toggleDock(useStore.getState().chats.find((c) => c.id === useStore.getState().activeId)?.cwd)) }
      else if (mod && e.key.toLowerCase() === 'k') { e.preventDefault(); setPalette((p) => !p) }
      else if (mod && e.shiftKey && e.key.toLowerCase() === 'o') { e.preventDefault(); newChat() }
      else if (mod && e.key.toLowerCase() === 'b') { e.preventDefault(); useStore.getState().setSidebar(!useStore.getState().sidebarOpen) }
      else if (mod && e.key === ',') { e.preventDefault(); useStore.getState().openSettings() }
      else if (e.key === 'Escape') {
        const s = useStore.getState()
        if (s.settingsOpen) s.closeSettings()
        else if (s.panel && !(e.target as HTMLElement)?.closest?.('textarea,input')) s.setPanel(null)
      }
    }
    const imp = () => importRef.current?.click()
    const openSearch = () => setPalette(true)
    window.addEventListener('keydown', key)
    window.addEventListener('koko:import', imp)
    window.addEventListener('koko:search', openSearch)
    return () => { window.removeEventListener('keydown', key); window.removeEventListener('koko:import', imp); window.removeEventListener('koko:search', openSearch) }
  }, [newChat])

  const startResize = (e: React.PointerEvent) => dragResize(e, (x) => clampWidth(innerWidth - x - 12, 360, Math.min(1100, innerWidth - (sidebarOpen ? sw : 0) - 380)), setPw, 'koko:panelw')
  useEffect(() => { if (hydrated && !chats.find((c) => c.id === activeId)) newChat() }, [hydrated]) // eslint-disable-line
  // the model menu shows the model of the chat you are looking at, and follow-ups use it (a chat started from quick ask keeps the model you picked there)
  const chatModel = useStore((s) => { const c = s.chats.find((x) => x.id === s.activeId); return c?.providerId && c?.model ? `${c.providerId}\n${c.model}` : '' })
  useEffect(() => {
    if (!hydrated || !chatModel) return
    const [providerId, model] = chatModel.split('\n')
    const s = useStore.getState()
    if (s.selected?.providerId === providerId && s.selected.model === model) return
    if (s.providers.some((p) => p.id === providerId && p.models.some((m) => m.id === model))) useStore.setState({ selected: { providerId, model } })
  }, [hydrated, chatModel])
  useMigrationResult(hydrated)
  // ⌘, from the Mac app menu
  useEffect(() => koko()?.onOpenSettings?.(() => useStore.getState().openSettings()), [])
  // a question typed into the floating quick-ask window: start a new chat with it
  useEffect(() => {
    if (!hydrated) return
    return koko()?.quick.onSubmit(async (p) => {
      const st = useStore.getState()
      const id = st.newChat()
      if (p.providerId && p.model) useStore.setState((s) => ({ chats: s.chats.map((c) => (c.id === id ? { ...c, providerId: p.providerId, model: p.model } : c)) }))
      const att = p.image ? [{ id: Math.random().toString(36).slice(2), name: 'screenshot.png', mime: 'image/png', dataUrl: p.image, kind: 'image' as const }] : []
      await useStore.getState().send(p.text || 'What is on this screenshot? Describe it and point out anything notable.', att)
    })
  }, [hydrated])
  useEffect(() => { if (hydrated) { startAutoSync(); startPlugins(); void resumeOneMinSignIn(); startScheduler(); if (isDesktop()) startRemoteHost() } }, [hydrated])
  // only once saved data has loaded: changing anything earlier saves the empty starting state over it
  useEffect(() => { if (hydrated && innerWidth < 900) setSidebar(false) }, [hydrated]) // eslint-disable-line

  const artifact = panel?.kind === 'artifact'
    ? chats.flatMap((c) => c.messages).find((m) => m.id === panel.messageId)?.artifacts?.find((a) => a.id === panel.artifactId)
    : undefined

  const startDockResize = (e: React.PointerEvent) => dragResize(e, (x) => clampWidth(innerWidth - x - 12, 320, Math.min(1000, innerWidth - (sidebarOpen ? sw : 0) - 380)), setDw, 'koko:dockw')
  const startSidebarResize = (e: React.PointerEvent) => dragResize(e, (x) => clampWidth(x - 12, 220, Math.min(480, innerWidth * 0.4)), setSw, 'koko:sidew')

  if (!hydrated) return null
  return (
    <MermaidActions.Provider value={mermaidActions}>
      <div className="relative z-10 flex h-full flex-col">
      {mac && <TitleBar />}
      <div className={'flex min-h-0 flex-1 gap-3 p-3' + (mac ? ' pt-0' : '')}>
        {!tasksOpen && sidebarOpen && (
          <>
            <div className="fixed inset-0 z-40 bg-black/30 backdrop-blur-[2px] lg:hidden" onClick={() => setSidebar(false)} />
            <div style={{ ['--sw' as any]: sw + 'px' }} className="fixed inset-y-3 left-3 z-50 w-72 lg:relative lg:inset-auto lg:z-20 lg:w-[var(--sw)] lg:max-w-[40vw] lg:shrink-0">
              <Sidebar />
              <div role="separator" aria-orientation="vertical" aria-label="Resize sidebar" title="Drag to resize, double-click to reset" onPointerDown={startSidebarResize} onDoubleClick={() => { setSw(288); localStorage.removeItem('koko:sidew') }} className="absolute -right-2.5 inset-y-6 z-10 hidden resize-grip w-2 cursor-col-resize text-fg transition hover:text-accent lg:block" />
            </div>
          </>
        )}
        {tasksOpen ? <Tasks /> : <main className="relative min-w-0 flex-1"><TopBar /><ChatView /></main>}
        {panel && (artifact || panel.kind === 'sources') && (
          <div style={{ ['--pw' as any]: pw + 'px' }} className="group/rs fixed inset-3 z-40 lg:relative lg:inset-auto lg:z-20 lg:w-[var(--pw)] lg:shrink-0">
            <div onPointerDown={startResize} onDoubleClick={() => { setPw(640); localStorage.removeItem('koko:panelw') }} className="absolute -left-2.5 inset-y-6 z-10 hidden resize-grip w-2 cursor-col-resize text-fg transition hover:text-accent lg:block" />
            {artifact ? <ArtifactPanel artifact={artifact} /> : panel.kind === 'sources' ? <SourcesPanel messageId={panel.messageId} /> : null}
          </div>
        )}
        {desktop && (
          <div style={{ ['--dw' as any]: dw + 'px' }} className={showDock ? 'group/dk fixed inset-3 z-40 lg:relative lg:inset-auto lg:z-20 lg:w-[var(--dw)] lg:shrink-0' : 'hidden'}>
            {showDock && <div onPointerDown={startDockResize} onDoubleClick={() => { setDw(520); localStorage.removeItem('koko:dockw') }} className="absolute -left-2.5 inset-y-6 z-10 hidden resize-grip w-2 cursor-col-resize text-fg transition hover:text-accent lg:block" />}
            <Dock cwd={activeCwd} />
          </div>
        )}
      </div>
      </div>
      <SettingsModal />
      <CommandPalette open={palette} onClose={() => setPalette(false)} />
      <Toasts />
      <ConfirmHost />
      <Onboarding />
      <SelectionQuote />
      <ShareDialog />
      <ProjectDialog />
      <BypassWarning />
      <PluginModalHost />
      <input ref={importRef} type="file" accept="application/json" hidden onChange={async (e) => {
        const f = e.target.files?.[0]; e.target.value = ''
        if (!f) return
        try { const c = await readChatsJson(f); importChats(c); toast.success(`Imported ${c.length} chat${c.length === 1 ? '' : 's'}`) } catch (err: any) { toast.error(err.message) }
      }} />
    </MermaidActions.Provider>
  )
}
