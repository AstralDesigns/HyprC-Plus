import React, { Component, useEffect, useRef, useState, ReactNode } from 'react';
import { useStore, setStore, getStore, storeActions, PRESET_MODELS, persistStoreNow } from './store';
import { bridge } from './bridge';
import { Header } from './components/Header';
import { Sidebar } from './components/Sidebar';
import { Canvas } from './components/Canvas';
import { ChatPanel } from './components/ChatPanel';
import { PasswordPromptDialog } from './components/PasswordPromptDialog';
import { WorkspaceFileDialog } from './components/WorkspaceFileDialog';
import { NewFileDialog } from './components/office/NewFileDialog';
import { agentEngine } from './engine/agent-engine';

// Lazy-load heavy panels/modals so startup only parses core editor + chat UI.
const ModelManager = React.lazy(() => import('./components/ModelManager').then(m => ({ default: m.ModelManager })));
const ProfileModal = React.lazy(() => import('./components/ProfileModal').then(m => ({ default: m.ProfileModal })));
const MemoryPanel = React.lazy(() => import('./components/MemoryPanel').then(m => ({ default: m.MemoryPanel })));
const TerminalPanel = React.lazy(() => import('./components/TerminalPanel').then(m => ({ default: m.TerminalPanel })));
const OfficePrintDialog = React.lazy(() => import('./components/office/OfficePrintDialog').then(m => ({ default: m.OfficePrintDialog })));

interface ErrorBoundaryProps { children: ReactNode; }
interface ErrorBoundaryState { hasError: boolean; error: Error | null; }

class AppErrorBoundary extends Component<ErrorBoundaryProps, ErrorBoundaryState> {
  constructor(props: ErrorBoundaryProps) {
    super(props);
    this.state = { hasError: false, error: null };
  }
  static getDerivedStateFromError(error: Error): ErrorBoundaryState {
    return { hasError: true, error };
  }
  componentDidCatch(error: Error, info: any) {
    console.error('[AppErrorBoundary] Render error caught:', error, info?.componentStack || '');
    try {
      if ((agentEngine as any)?.cancel) (agentEngine as any).cancel();
    } catch (_) { /* noop */ }
    try {
      persistStoreNow();
    } catch (_) { /* noop */ }
  }
  private handleReset = () => {
    this.setState({ hasError: false, error: null });
    try { setStore({ modelStatus: 'ready', agentRunning: false }); } catch (_) { /* noop */ }
  };
  render() {
    if (this.state.hasError) {
      return (
        <div style={{
          width: '100%', height: '100%',
          display: 'flex', alignItems: 'center', justifyContent: 'center',
          padding: 24,
        }}>
          <div style={{
            maxWidth: 520,
            padding: 20,
            borderRadius: 12,
            background: 'rgba(20,28,34,0.85)',
            border: '1px solid rgba(240,128,128,0.3)',
            color: 'var(--text, #e4eef3)',
            fontFamily: "'FantasqueSansM Nerd Font Mono', monospace",
          }}>
            <h3 style={{ margin: '0 0 10px', color: 'var(--accent-red, #f8afa6)' }}>
              ⚠ Render Error Caught
            </h3>
            <pre style={{
              margin: 0, padding: 10,
              whiteSpace: 'pre-wrap', wordBreak: 'break-word',
              fontSize: 11, lineHeight: 1.5,
              background: 'rgba(0,0,0,0.25)',
              borderRadius: 6,
            }}>
              {this.state.error?.stack || this.state.error?.message || String(this.state.error)}
            </pre>
            <div style={{ marginTop: 14, display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
              <button
                onClick={this.handleReset}
                style={{
                  padding: '6px 14px',
                  borderRadius: 6,
                  border: '1px solid rgba(169,197,207,0.3)',
                  background: 'rgba(169,197,207,0.15)',
                  color: 'var(--accent-cyan, #a9c5cf)',
                  fontSize: 12, fontWeight: 600,
                  cursor: 'pointer',
                }}
              >
                Recover UI
              </button>
            </div>
          </div>
        </div>
      );
    }
    return this.props.children;
  }
}

export const App: React.FC = () => {
  const [store] = useStore();
  const appRootRef = useRef<HTMLDivElement>(null);
  // Defer mounting xterm.js + PTY terminal until first open; keep mounted
  // afterwards so live shell sessions survive hide/show.
  const [terminalMounted, setTerminalMounted] = useState(() => !!store.terminalVisible);
  useEffect(() => {
    if (store.terminalVisible && !terminalMounted) setTerminalMounted(true);
  }, [store.terminalVisible, terminalMounted]);
  // Lazily mount OfficePrintDialog only once an `office:print` event fires, so
  // SheetJS/officeInterop stays completely unloaded during normal coding sessions.
  const [pendingPrint, setPendingPrint] = useState<any>(null);
  useEffect(() => {
    const onPrint = (e: Event) => {
      const detail = (e as CustomEvent).detail;
      if (detail) setPendingPrint(detail);
    };
    window.addEventListener('office:print', onPrint);
    return () => window.removeEventListener('office:print', onPrint);
  }, []);
  // ── FOUC gate ────────────────────────────────────────────────────────────
  // Hold the app invisible until the durable store state is present.
  // When agent_loopback_server pre-injects __hyprcandyPendingStoreState,
  // settled is true immediately without any flash or delay.
  // Otherwise, await the agent_store_state event (with a 1000ms safety timeout).
  const [settled, setSettled] = useState(() => {
    return !!(window as any).__hyprcandyPendingStoreState;
  });
  useEffect(() => {
    if (settled) return;
    if ((window as any).__hyprcandyPendingStoreState != null) {
      setSettled(true);
      return;
    }
    let done = false;
    const markSettled = () => {
      if (done) return;
      done = true;
      setSettled(true);
    };
    window.addEventListener('agent_store_state', markSettled, { once: true });
    const timer = setTimeout(markSettled, 1000);
    return () => {
      window.removeEventListener('agent_store_state', markSettled);
      clearTimeout(timer);
    };
  }, [settled]);

  useEffect(() => {
    const family = store.editorFontFamily || 'FantasqueSansM Nerd Font Mono';
    const fontStack = `'${family}', 'FantasqueSansM Nerd Font Mono', 'JetBrainsMono Nerd Font Mono', ui-monospace, monospace`;
    document.documentElement.style.setProperty('--font-mono', fontStack);
    document.documentElement.style.setProperty('--font-sans', fontStack);
    document.documentElement.style.setProperty('--editor-font-size', `${store.editorFontSize || 13}px`);
  }, [store.editorFontFamily, store.editorFontSize]);

  useEffect(() => {
    storeActions.refreshPendingFiles();
    bridge.onThemeChange((cssVars) => {
      console.log('Applied live theme variables from GTK4:', Object.keys(cssVars).length);
      window.dispatchEvent(new CustomEvent('matugen_theme_changed', { detail: cssVars }));
    });

    // Ollama auto-start and background polling disabled (Local Ollama hidden).

    const onToggleSidebar = () => storeActions.toggleSidebar();
    const onToggleChat = () => storeActions.toggleChat();
    const onToggleTerminal = () => storeActions.toggleTerminal();
    const onToggleModel = () => setStore(prev => ({ modelManagerOpen: !prev.modelManagerOpen }));
    const onNewChat = () => storeActions.createSession();
    const onOpenFile = (e: any) => {
      if (e.detail?.path) {
        try {
          storeActions.openFileByPath(e.detail.path);
        } catch (err) {
          console.warn('agent_open_file handler error:', err);
        }
      }
    };

    const onUnhandledRejection = (ev: PromiseRejectionEvent) => {
      console.warn('[App] unhandledrejection:', ev.reason);
      const msg = ev?.reason?.message || String(ev?.reason || 'unknown');
      if (msg.includes('AbortError') || msg.includes('The user aborted a request')) {
        ev.preventDefault();
        return;
      }
      try {
        setStore(prev => prev.agentRunning
          ? { agentRunning: false, modelStatus: 'error', downloadProgress: { progress: 0, text: `Generation error: ${msg.slice(0, 120)}` } }
          : {});
      } catch (_) { /* noop */ }
    };

    const onUncaughtError = (ev: ErrorEvent) => {
      console.error('[App] error:', ev.error || ev.message);
    };

    const onBeforeUnload = () => {
      try {
        persistStoreNow();
        agentEngine.cancel();
      } catch (_) { /* noop */ }
    };

    window.addEventListener('agent_toggle_sidebar', onToggleSidebar);
    window.addEventListener('agent_toggle_chat', onToggleChat);
    window.addEventListener('agent_toggle_terminal', onToggleTerminal);
    window.addEventListener('agent_toggle_model_manager', onToggleModel);
    window.addEventListener('agent_new_chat', onNewChat);
    window.addEventListener('agent_open_file', onOpenFile);
    window.addEventListener('unhandledrejection', onUnhandledRejection);
    window.addEventListener('error', onUncaughtError);
    window.addEventListener('beforeunload', onBeforeUnload);

    // §3.1 (rev. Option A) — Ctrl/Cmd+N starts a new Quest from the keyboard,
    // mirroring the ChatPanel Quests dropdown and the agent_new_chat host event.
    const onKeyDown = (ev: KeyboardEvent) => {
      // Ctrl/Cmd+Shift+S = Save As (portal dialog → redirect tab); Ctrl/Cmd+S =
      // plain save of the active pane. The Shift branch is tested first so the
      // bare-save branch never swallows Ctrl+Shift+S.
      if ((ev.ctrlKey || ev.metaKey) && ev.key.toLowerCase() === 's' && ev.shiftKey) {
        ev.preventDefault();
        const id = getStore().activePaneId;
        if (id) void storeActions.saveFileAs(id);
        return;
      }
      if ((ev.ctrlKey || ev.metaKey) && ev.key.toLowerCase() === 's') {
        ev.preventDefault();
        const id = getStore().activePaneId;
        if (id) void storeActions.saveFile(id);
        return;
      }
      // Ctrl/Cmd+N creates a new file tab (matches the File > New File label).
      // New Quest (a fresh chat session) moves to Ctrl/Cmd+Shift+N so it stays
      // on the keyboard.
      if ((ev.ctrlKey || ev.metaKey) && (ev.key === 'n' || ev.key === 'N')) {
        ev.preventDefault();
        if (ev.shiftKey) storeActions.createSession();
        else window.dispatchEvent(new CustomEvent('app:new-file-dialog'));
        return;
      }
      // Ctrl + / Ctrl - / Ctrl 0 adjusts Monaco editor font size (10-22px).
      if ((ev.ctrlKey || ev.metaKey) && !ev.altKey && (ev.key === '=' || ev.key === '+' || ev.code === 'Equal' || ev.code === 'NumpadAdd')) {
        ev.preventDefault();
        ev.stopPropagation();
        const cur = getStore().editorFontSize || 13;
        setStore({ editorFontSize: Math.min(22, cur + 1) });
        return;
      }
      if ((ev.ctrlKey || ev.metaKey) && !ev.altKey && (ev.key === '-' || ev.key === '_' || ev.code === 'Minus' || ev.code === 'NumpadSubtract')) {
        ev.preventDefault();
        ev.stopPropagation();
        const cur = getStore().editorFontSize || 13;
        setStore({ editorFontSize: Math.max(10, cur - 1) });
        return;
      }
      if ((ev.ctrlKey || ev.metaKey) && !ev.altKey && !ev.shiftKey && (ev.key === '0' || ev.code === 'Digit0' || ev.code === 'Numpad0')) {
        ev.preventDefault();
        ev.stopPropagation();
        setStore({ editorFontSize: 13 });
        return;
      }
      // Ctrl+W closes the active canvas tab.
      if ((ev.ctrlKey || ev.metaKey) && !ev.shiftKey && !ev.altKey && (ev.key === 'w' || ev.key === 'W')) {
        const st = getStore();
        if (st.activePaneId) {
          ev.preventDefault();
          ev.stopPropagation();
          storeActions.closeFile(st.activePaneId);
        }
        return;
      }
      // Ctrl+Alt+C copies the active tab's file path.
      if (ev.ctrlKey && ev.altKey && !ev.shiftKey && (ev.key === 'c' || ev.key === 'C')) {
        const st = getStore();
        const active = st.panes.find((p) => p.id === st.activePaneId);
        if (active?.path) {
          ev.preventDefault();
          ev.stopPropagation();
          void bridge.copyToClipboard(active.path);
        }
        return;
      }
      // Ctrl+Tab / Ctrl+Shift+Tab cycles the active canvas tab. Handled at the
      // window level so it works regardless of whether focus is in the editor,
      // a tab, or the chat composer.
      if (ev.ctrlKey && ev.key === 'Tab') {
        ev.preventDefault();
        storeActions.cycleActivePane(ev.shiftKey ? -1 : 1);
        return;
      }
      // Ctrl+O opens a file via the workspace picker (active file's dir, or Home).
      if ((ev.ctrlKey || ev.metaKey) && (ev.key === 'o' || ev.key === 'O')) {
        ev.preventDefault();
        const st = getStore();
        const active = st.panes.find((p) => p.id === st.activePaneId);
        const ap = active?.path || '';
        const startFolder = ap.startsWith('/') ? (ap.slice(0, ap.lastIndexOf('/')) || '/') : undefined;
        void bridge.openFileDialog({ directory: false, currentFolder: startFolder }).then((picked) => {
          if (picked) storeActions.openFileByPath(picked);
        });
        return;
      }
      // Ctrl+1 / Ctrl+2 toggle the floating side panels (same key shows/hides).
      if ((ev.ctrlKey || ev.metaKey) && (ev.key === '1' || ev.code === 'Digit1')) {
        ev.preventDefault();
        ev.stopPropagation();
        storeActions.toggleSidebar();
        return;
      }
      if ((ev.ctrlKey || ev.metaKey) && (ev.key === '2' || ev.code === 'Digit2')) {
        ev.preventDefault();
        ev.stopPropagation();
        storeActions.toggleChat();
        return;
      }
      // Ctrl+3 toggles the embedded terminal panel.
      if ((ev.ctrlKey || ev.metaKey) && (ev.key === '3' || ev.code === 'Digit3')) {
        ev.preventDefault();
        ev.stopPropagation();
        storeActions.toggleTerminal();
        return;
      }
    };
    window.addEventListener('keydown', onKeyDown, { capture: true });

    // The host webview only receives key events once it holds keyboard focus,
    // which the compositor grants lazily. Give the page a focused element from
    // mount so the global keybinds above fire at workspace startup, before the
    // user clicks into a canvas (which is otherwise what pulls focus in).
    const focusRoot = () => { try { appRootRef.current?.focus({ preventScroll: true }); } catch { /* noop */ } };
    focusRoot();
    requestAnimationFrame(focusRoot);
    setTimeout(focusRoot, 150);

    // Auto-activate last active Cloud tab model/provider if saved from previous session.
    {
      const autoActivateCloudModel = async () => {
        const current = getStore();
        if (current.inferenceMode === 'byok' && current.byokProvider) {
          const providerId = current.byokProvider;
          const modelId = current.byokModel || current.activeModel || '';
          try {
            let key: string | null = current.byokKeys[providerId] || null;
            if (!key) {
              key = await bridge.lookupSecret(providerId);
            }
            if (key) {
              for (let attempt = 0; attempt < 8; attempt++) {
                try {
                  await bridge.runtimeRequest('/api/byok/set', {
                    provider: providerId,
                    api_key: key,
                    set_active: true,
                  });
                  await bridge.runtimeRequest(`/api/byok/activate/${providerId}`);
                  break;
                } catch {
                  await new Promise(r => setTimeout(r, 600));
                }
              }
              setStore({
                inferenceMode: 'byok',
                byokProvider: providerId,
                byokModel: modelId,
                activeModel: modelId,
                modelStatus: 'ready',
                byokKeys: { ...current.byokKeys, [providerId]: key },
              });
              bridge.notifyModelStatus(true, modelId);
              console.log(`[agent-app] Auto-activated last cloud provider ${providerId} (${modelId})`);
            }
          } catch (err: any) {
            console.warn('[agent-app] Could not auto-activate cloud model:', err?.message || err);
          }
        } else if (current.inferenceMode === 'cloud' && current.cloudModel) {
          setStore({
            inferenceMode: 'cloud',
            modelStatus: 'ready',
            activeModel: current.cloudModel,
          });
          bridge.notifyModelStatus(true, current.cloudModel);
        }
      };
      autoActivateCloudModel();
    }

    return () => {
      window.removeEventListener('agent_toggle_sidebar', onToggleSidebar);
      window.removeEventListener('agent_toggle_chat', onToggleChat);
      window.removeEventListener('agent_toggle_terminal', onToggleTerminal);
      window.removeEventListener('agent_toggle_model_manager', onToggleModel);
      window.removeEventListener('agent_new_chat', onNewChat);
      window.removeEventListener('agent_open_file', onOpenFile);
      window.removeEventListener('unhandledrejection', onUnhandledRejection);
      window.removeEventListener('error', onUncaughtError);
      window.removeEventListener('beforeunload', onBeforeUnload);
      window.removeEventListener('keydown', onKeyDown, { capture: true });
      try { persistStoreNow(); } catch (_) { /* noop */ }
    };
  }, []);

  const workspaceRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const el = workspaceRef.current;
    if (!el) return;
    const enforceZeroScrollLeft = () => {
      if (el.scrollLeft !== 0) el.scrollLeft = 0;
    };
    el.addEventListener('scroll', enforceZeroScrollLeft);
    return () => el.removeEventListener('scroll', enforceZeroScrollLeft);
  }, []);

  // Suppress QtWebEngine's native context menu (Back/Forward/Reload/Save page)
  // across workspace dialogs, panels, and canvases while preserving custom
  // React context menus and leaving the Web Preview iframe untouched.
  useEffect(() => {
    const onContextMenu = (e: MouseEvent) => {
      if (e.defaultPrevented) return;
      if (e.target instanceof Element && e.target.closest('.web-preview-frame')) return;
      e.preventDefault();
    };
    document.addEventListener('contextmenu', onContextMenu);
    return () => document.removeEventListener('contextmenu', onContextMenu);
  }, []);

  // External-change detection. The inotify feed (fs_drain, separate effect
  // below) is the instant path; pollFilesystem is the mtime fallback that also
  // covers files outside the watched set. Neither is gated on
  // document.hasFocus() — in an embedded QtWebEngine view that flag is
  // unreliable and was why a background edit could go unnoticed. git status
  // churn stays focus-gated. refreshGitStatus/pollFilesystem coalesce.
  useEffect(() => {
    const tick = () => {
      storeActions.pollFilesystem();
      if (document.hasFocus() && getStore().projectPath) storeActions.refreshGitStatus();
    };
    tick();
    const id = setInterval(tick, 5000);
    const onFocus = () => { storeActions.pollFilesystem(); storeActions.refreshGitStatus(); };
    window.addEventListener('focus', onFocus);
    return () => { clearInterval(id); window.removeEventListener('focus', onFocus); };
  }, []);

  // Agent-driven web preview: the runtime holds the last web_preview_open
  // request (same poll pattern as chat). When requestId advances, surface the
  // pane so the user sees exactly what the agent is about to test live.
  useEffect(() => {
    let last = -1;
    const id = setInterval(async () => {
      try {
        const s = await bridge.runtimeRequest('/api/web_preview/state', {}, 'GET', 4000);
        const rid = s?.requestId || 0;
        if (last === -1) { last = rid; return; }  // don't replay stale opens on boot
        if (rid > last && s?.url) {
          last = rid;
          storeActions.openPreview(s.url, s.title || undefined);
        }
      } catch { /* runtime offline */ }
    }, 2000);
    return () => clearInterval(id);
  }, []);

  // Drain buffered inotify events from the host watcher and apply them. Cheap
  // (the server returns a small list), so a short tick + focus gives near-
  // real-time updates without per-file polling.
  useEffect(() => {
    let busy = false;
    const drain = async () => {
      if (busy) return;
      busy = true;
      try {
        const res = await bridge.fsDrain();
        const paths = res?.paths;
        if (paths && paths.length) await storeActions.handleFsEvents(paths);
      } catch { /* loopback offline / stale server: the mtime poll covers it */ }
      finally { busy = false; }
    };
    const id = setInterval(drain, 1200);
    window.addEventListener('focus', drain);
    return () => { clearInterval(id); window.removeEventListener('focus', drain); };
  }, []);

  // mtime fallback for media galleries. The drain above is the fast path, but if
  // the host has no inotifywait a gallery's tiles would never change, since they
  // are a folder snapshot. Same directory-mtime approach the Sidebar uses for the
  // tree; a bare early return when no gallery tab is open, so the tick is free.
  useEffect(() => {
    const dirMtimes: Record<string, number> = {};
    const poll = async () => {
      const dirs = Array.from(new Set(
        getStore()
          .panes
          .filter(p => p.type === 'image-gallery' || p.type === 'video-gallery')
          .map(p => (p.path || '').slice(0, (p.path || '').lastIndexOf('/')) || '/'),
      ));
      if (!dirs.length) return;
      let res: Record<string, number>;
      try { res = await bridge.statFiles([], dirs); } catch { return; }
      for (const d of dirs) {
        const m = res[d];
        if (!m) { delete dirMtimes[d]; continue; }
        const prev = dirMtimes[d];
        if (prev === undefined) { dirMtimes[d] = m; continue; }
        if (m === prev) continue;
        dirMtimes[d] = m;
        void storeActions.refreshMediaGalleries(d);
      }
    };
    void poll();
    const timer = setInterval(poll, 5000);
    return () => clearInterval(timer);
  }, []);

  // Gumroad Agents subscription re-validation. Hourly (and once at boot) verify
  // the stored key: an active signal refreshes the grace clock. A confirmed
  // inactive key keeps the UI unlocked for a 24h grace — long enough for Gumroad
  // auto-renewal or a re-entered key to flip it back — then clears the license,
  // which re-gates the Agents tab and chat panel (both gate on byokLicenseKey).
  // Transient network errors never re-gate; only a confirmed-inactive status
  // past the grace window does, so an offline blip can't lock out a payer.
  useEffect(() => {
    const GRACE_MS = 24 * 60 * 60 * 1000;
    const CHECK_MS = 60 * 60 * 1000;
    let busy = false;
    const recheck = async () => {
      const key = getStore().byokLicenseKey;
      if (!key || busy) return;
      busy = true;
      try {
        const res = await bridge.runtimeRequest('/api/license/verify', { license_key: key });
        if (res?.ok && res.active !== false) {
          setStore({ licenseLastActiveAt: Date.now() });
        } else if (res?.ok && res.active === false) {
          const last = getStore().licenseLastActiveAt || 0;
          if (Date.now() - last > GRACE_MS) {
            setStore({ byokLicenseKey: '', byokLicenseInstanceId: '', licenseLastActiveAt: 0 });
          }
        }
        // !res (unreachable / offline): leave state untouched, retry next tick.
      } catch { /* offline: grace clock untouched */ }
      finally { busy = false; }
    };
    recheck();
    const id = setInterval(recheck, CHECK_MS);
    return () => clearInterval(id);
  }, []);

  return (
    <AppErrorBoundary>
      <div
        className="app-container"
        ref={appRootRef}
        tabIndex={-1}
        style={{ opacity: settled ? 1 : 0, transition: 'opacity 0.15s ease' }}
      >
        <Header />

        <div className="workspace-container" ref={workspaceRef}>
          <main className="canvas-main-area">
            <Canvas />
          </main>

          {/* Shared transparent click-away backdrop — appears behind both panels
              (z-index 49) but above the canvas (z-index 0). Clicking it closes
              whichever of Sidebar / ChatPanel are open, same UX as ModelManager. */}
          {(store.sidebarVisible || store.chatVisible) && (
            <div
              className="panels-backdrop"
              onClick={() => {
                if (store.sidebarVisible) storeActions.setSidebarVisible(false);
                if (store.chatVisible) storeActions.setChatVisible(false);
              }}
              onContextMenu={(e) => e.preventDefault()}
            />
          )}

          <aside
            className={`sidebar-panel ${store.sidebarVisible ? 'sidebar-visible' : ''}`}
            style={{ width: `calc(${store.sidebarWidth}px + var(--sidebar-preview-width, 300px))` }}
          >
            <Sidebar />
          </aside>

          <aside
            className={`chat-panel ${store.chatVisible ? 'chat-visible' : ''}`}
            style={{ width: `${store.chatWidth}px` }}
          >
            <ChatPanel />
          </aside>

          {terminalMounted && (
            <React.Suspense fallback={null}>
              <TerminalPanel />
            </React.Suspense>
          )}
        </div>

        <React.Suspense fallback={null}>
          {store.modelManagerOpen && <ModelManager />}
          {store.profileOpen && <ProfileModal />}
          {store.memoryPanelOpen && <MemoryPanel />}
          {pendingPrint && <OfficePrintDialog initialRequest={pendingPrint} />}
        </React.Suspense>
        <PasswordPromptDialog />
        <WorkspaceFileDialog />
        <NewFileDialog />
      </div>
    </AppErrorBoundary>
  );
};
