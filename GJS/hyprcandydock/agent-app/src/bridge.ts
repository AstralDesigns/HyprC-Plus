/**
 * Host <-> React Bridge (Quickshell/Qt6-WebEngine host, formerly GJS)
 * Handles asynchronous IPC with the HyprCandy launcher host.
 *
 * BYOK and managed-cloud inference go through the local Python runtime server
 * via runtimeRequest(), which the host proxies to http://127.0.0.1:17900.
 * Local inference (llama.cpp, WebLLM) is fully retired — BYOK and cloud only.
 */

import { requestWorkspaceFileDialog } from './components/WorkspaceFileDialog';

export interface HostMessage {
  id?: string;
  type: string;
  action?: string;
  payload?: any;
  error?: string;
}

type MessageCallback = (payload: any) => void;

class AgentBridge {
  private pendingRequests = new Map<string, { resolve: (val: any) => void; reject: (err: any) => void }>();
  private themeListeners: Array<(cssVars: Record<string, string>) => void> = [];

  // The host bridge surface (`window.webkit.messageHandlers.agent`) is NOT
  // provided natively by QtWebEngine — it exists only because the loopback
  // server splices BRIDGE_SHIM into <head> at document-start. Whether it is
  // present when this module's `new AgentBridge()` runs is a boot race (a
  // restored session can init the bundle before the shim lands). Latching the
  // flag once in the constructor used to freeze that race outcome: a false
  // read stuck the whole app in the dev-fallback mock path (folder expand /
  // search / open / save / clipboard / chat silently degraded) until the
  // WebEngineView was recreated. Re-probe live instead so the first action
  // after the shim attaches uses the real host.
  private get hostReady(): boolean {
    const w = typeof window !== 'undefined' ? (window as any) : undefined;
    return !!(w?.webkit?.messageHandlers?.agent);
  }

  constructor() {
    if (typeof window !== 'undefined') {
      // Direct hook called by GJS run_javascript / evaluate_javascript
      (window as any).__hyprcandy_agent_dispatch = (msg: HostMessage) => {
        this.handleIncoming(msg);
      };

      // CustomEvent listener fallback
      window.addEventListener('agent_host_message', (e: any) => {
        if (e.detail) {
          this.handleIncoming(e.detail);
        }
      });
    }
  }

  private handleIncoming(msg: HostMessage) {
    if (msg.type === 'runtime_config' && msg.payload) {
      if (msg.payload.homeDir) (window as any).__hyprcandyHome = msg.payload.homeDir;
      // The explorer's Files tab initializes to a '' placeholder (the real
      // user's HOME is unknown at build time). Once the host reports it, seed
      // the Files tab root — but never clobber a returning user's persisted
      // location, which store_state hydration already restored above. This is
      // purely the Files-tab home; it never seeds a project. Projects stay
      // empty until the user picks a folder via the sidebar dialog
      // (Sidebar.tsx -> setStore({ projectPath })), honoring "only resolve
      // what the user selects" on a fresh install.
      const store = (window as any).agent?.store?.();
      if (msg.payload.homeDir && !store?.currentPath) {
        (window as any).agent?.setStore?.({
          currentPath: msg.payload.homeDir,
          navigationHistory: [msg.payload.homeDir],
        });
      }
      window.dispatchEvent(new CustomEvent('agent_runtime_config', { detail: msg.payload }));
      return;
    }
    if (msg.type === 'theme_update' && msg.payload) {
      this.applyTheme(msg.payload);
      // Store raw vars for Monaco to read directly (avoids getComputedStyle timing race)
      (window as any).__hyprcandyThemeVars = msg.payload;
      // Signal Monaco to re-register the matugen theme with fresh injected colors
      window.dispatchEvent(new CustomEvent('matugen_theme_changed'));
      this.themeListeners.forEach(cb => cb(msg.payload));
      return;
    }

    if (msg.type === 'store_state' && msg.payload) {
      // Durable store blob from the loopback server's bootstrap reply. The
      // store module may not have registered its listener yet (module init
      // order), so stash it on window as well as re-emitting.
      (window as any).__hyprcandyPendingStoreState = msg.payload;
      window.dispatchEvent(new CustomEvent('agent_store_state', { detail: msg.payload }));
      return;
    }

    if (msg.type === 'user_prompt' && msg.payload) {
      window.dispatchEvent(new CustomEvent('agent_user_prompt', { detail: msg.payload }));
      return;
    }

    if (msg.type === 'toggle_sidebar') {
      window.dispatchEvent(new CustomEvent('agent_toggle_sidebar'));
      return;
    }

    if (msg.type === 'toggle_chat') {
      window.dispatchEvent(new CustomEvent('agent_toggle_chat'));
      return;
    }

    if (msg.type === 'toggle_terminal') {
      window.dispatchEvent(new CustomEvent('agent_toggle_terminal'));
      return;
    }

    if (msg.type === 'toggle_model_manager') {
      window.dispatchEvent(new CustomEvent('agent_toggle_model_manager'));
      return;
    }

    if (msg.type === 'new_chat') {
      window.dispatchEvent(new CustomEvent('agent_new_chat'));
      return;
    }

    if (msg.id && this.pendingRequests.has(msg.id)) {
      const { resolve, reject } = this.pendingRequests.get(msg.id)!;
      this.pendingRequests.delete(msg.id);
      if (msg.error) {
        reject(new Error(msg.error));
      } else {
        resolve(msg.payload);
      }
    }
  }

  private postToHost(action: string, payload: any = {}, timeoutMs = 30000): Promise<any> {
    const id = 'req_' + Math.random().toString(36).substring(2, 9) + '_' + Date.now();

    return new Promise((resolve, reject) => {
      let settled = false;
      let timer: ReturnType<typeof setTimeout> | null = null;

      const finish = (fn: (v: any) => void, v: any) => {
        if (settled) return;
        settled = true;
        if (timer) clearTimeout(timer);
        this.pendingRequests.delete(id);
        fn(v);
      };

      // Bounds worst case: if GJS or the host never answers (a stuck HTTP
      // call, a crashed helper process, etc.) this request would otherwise
      // sit in pendingRequests forever. 0 disables the timeout for actions
      // that can legitimately run a long time (shell commands, downloads).
      if (timeoutMs > 0) {
        timer = setTimeout(() => finish(reject, new Error(`${action} timed out after ${timeoutMs}ms`)), timeoutMs);
      }

      this.pendingRequests.set(id, { resolve: (v) => finish(resolve, v), reject: (e) => finish(reject, e) });

      const envelope = { id, action, payload };

      if (this.hostReady) {
        try {
          (window as any).webkit.messageHandlers.agent.postMessage(JSON.stringify(envelope));
        } catch (e: any) {
          finish(reject, new Error(`Failed to post to WebKit messageHandler: ${e.message}`));
        }
      } else {
        // Fallback / Mock mode when outside WebKitGTK
        this.handleDevFallback(action, payload, id);
      }
    });
  }

  private handleDevFallback(action: string, payload: any, id: string) {
    setTimeout(async () => {
      try {
        if (action === 'web_search') {
          // Direct fetch to SearXNG if running locally
          try {
            const res = await fetch(`http://127.0.0.1:8080/search?q=${encodeURIComponent(payload.query)}&format=json`);
            if (res.ok) {
              const data = await res.json();
              this.handleIncoming({ id, type: 'response', payload: data.results?.slice(0, 5) || [] });
              return;
            }
          } catch {
            // fallback mock search
          }
          this.handleIncoming({
            id,
            type: 'response',
            payload: [
              { title: 'Search result for: ' + payload.query, url: 'https://github.com/searxng/searxng', content: 'SearXNG local metasearch response.' }
            ]
          });
        } else if (action === 'list_directory') {
          this.handleIncoming({
            id,
            type: 'response',
            payload: [
              { name: 'app-launcher.js', isDir: false, size: 1775115 },
              { name: 'config.js', isDir: false, size: 8986 },
              { name: 'searxng-settings', isDir: true, size: 0 },
              { name: 'style.css', isDir: false, size: 7385 }
            ]
          });
        } else if (action === 'read_file') {
          this.handleIncoming({ id, type: 'response', payload: `// Mock content for ${payload.path}` });
        } else if (action === 'write_file') {
          this.handleIncoming({ id, type: 'response', payload: { success: true } });
        } else if (action === 'write_file_b64') {
          this.handleIncoming({ id, type: 'response', payload: { success: true } });
        } else if (action === 'exec_command') {
          this.handleIncoming({ id, type: 'response', payload: { exitCode: 0, stdout: `Executed: ${payload.command}`, stderr: '' } });
        } else if (action === 'file_dialog') {
          this.handleIncoming({ id, type: 'response', payload: null });
        } else if (action === 'copy_to_clipboard') {
          try { await navigator.clipboard?.writeText(payload.text || ''); } catch { /* noop */ }
          this.handleIncoming({ id, type: 'response', payload: { ok: true } });
        } else if (action === 'stat_files') {
          this.handleIncoming({ id, type: 'response', payload: {} });
        } else if (action === 'search_files') {
          this.handleIncoming({ id, type: 'response', payload: [] });
        } else if (action === 'watch_paths') {
          this.handleIncoming({ id, type: 'response', payload: { ok: true } });
        } else if (action === 'fs_drain') {
          this.handleIncoming({ id, type: 'response', payload: { paths: [] } });
        } else {
          this.handleIncoming({ id, type: 'response', payload: { status: 'mock_ok' } });
        }
      } catch (err: any) {
        this.handleIncoming({ id, type: 'response', error: err.message });
      }
    }, 100);
  }

  public applyTheme(cssVars: Record<string, string>) {
    const root = document.documentElement;

    // ── Apply all raw variables ─────────────────────────────────────────
    for (const [key, value] of Object.entries(cssVars)) {
      if (key.startsWith('matugen_')) {
        // matugen_primary → --matugen-primary
        const varName = '--matugen-' + key.slice(8).replace(/_/g, '-');
        root.style.setProperty(varName, value);
      } else if (key.startsWith('wallust_')) {
        // wallust_color3 → --wallust-color3
        const varName = '--wallust-' + key.slice(8).replace(/_/g, '-');
        root.style.setProperty(varName, value);
      } else {
        // Raw matugen token (legacy, no prefix) → --matugen-*
        const varName = '--matugen-' + key.replace(/_/g, '-');
        root.style.setProperty(varName, value);
      }
    }

    // ── Derive semantic accent variables from live tokens ───────────────
    // Primary accent (cyan) = matugen primary_fixed_dim (perceptually bright)
    const primaryFixedDim = cssVars['matugen_primary_fixed_dim'] || cssVars['primary_fixed_dim'];
    if (primaryFixedDim) {
      root.style.setProperty('--accent-cyan', primaryFixedDim);
      root.style.setProperty('--text-accent', primaryFixedDim);
    }

    // Yellow accent = wallust color3 (amber/orange from the terminal palette)
    const wallustColor3 = cssVars['wallust_color3'];
    if (wallustColor3) {
      root.style.setProperty('--accent-yellow', wallustColor3);
    }

    // Green = wallust color2 (teal-green in this palette)
    const wallustColor2 = cssVars['wallust_color2'];
    if (wallustColor2) {
      root.style.setProperty('--accent-green', wallustColor2);
    }

    // Cyan variant = wallust color4 (bright teal)
    const wallustColor4 = cssVars['wallust_color4'];
    if (wallustColor4 && !primaryFixedDim) {
      root.style.setProperty('--accent-cyan', wallustColor4);
    }

    // Purple/tertiary = matugen tertiary token
    const tertiary = cssVars['matugen_tertiary'] || cssVars['tertiary'];
    if (tertiary) {
      root.style.setProperty('--accent-purple', tertiary);
    }

    // Surface / bg tokens from matugen surface containers
    const surfaceContainerHigh = cssVars['matugen_surface_container_high'] || cssVars['surface_container_high'];
    if (surfaceContainerHigh) {
      root.style.setProperty('--bg-block', surfaceContainerHigh + 'b3'); // ~70% opacity
    }
    const surfaceBright = cssVars['matugen_surface_bright'] || cssVars['surface_bright'];
    if (surfaceBright) {
      root.style.setProperty('--bg-card', surfaceBright + '99');
    }

    // Text tokens from on_surface
    const onSurface = cssVars['matugen_on_surface'] || cssVars['on_surface'];
    if (onSurface) root.style.setProperty('--text-primary', onSurface);
    const onSurfaceVariant = cssVars['matugen_on_surface_variant'] || cssVars['on_surface_variant'];
    if (onSurfaceVariant) root.style.setProperty('--text-secondary', onSurfaceVariant);
  }

  public onThemeChange(cb: (cssVars: Record<string, string>) => void) {
    this.themeListeners.push(cb);
  }

  /* Native Host Tools */

  public execCommand(command: string, cwd?: string): Promise<{ exitCode: number; stdout: string; stderr: string }> {
    return this.postToHost('exec_command', { command, cwd }, 0);
  }

  public readFile(path: string, offset?: number, limit?: number, password?: string): Promise<string> {
    return this.postToHost('read_file', { path, offset, limit, password });
  }

  public writeFile(path: string, content: string, password?: string): Promise<{ success: boolean }> {
    return this.postToHost('write_file', { path, content, password });
  }

  /**
   * Write raw binary bytes (base64) to a path so office exports
   * (.xlsx/.ods and PDF saves) update the on-system file in place instead of
   * relying on a browser download. Backed by the host's write_file_b64 action.
   */
  public writeBinaryFile(path: string, base64: string, password?: string): Promise<{ success: boolean }> {
    return this.postToHost('write_file_b64', { path, base64, password }, 60000);
  }

  public listDirectory(path: string, password?: string): Promise<Array<{ name: string; isDir: boolean; size: number }>> {
    return this.postToHost('list_directory', { path, password });
  }

  public openFileDialog(options?: { title?: string; directory?: boolean; currentFolder?: string; origin?: 'composer' | 'sidebar' | 'editor' }): Promise<string | null> {
    const internal = requestWorkspaceFileDialog({ ...(options || {}), save: false });
    if (internal) return internal;
    return this.postToHost('file_dialog', options || {});
  }

  /**
   * Internal workspace "Save As" picker (falls back to host portal if unmounted).
   * Returns the chosen target path without creating it — the caller writes the bytes.
   */
  public saveFileDialog(options?: { title?: string; suggestedName?: string; currentFolder?: string; origin?: 'composer' | 'sidebar' | 'editor' }): Promise<string | null> {
    const internal = requestWorkspaceFileDialog({ ...(options || {}), save: true });
    if (internal) return internal;
    return this.postToHost('file_dialog', { ...(options || {}), save: true });
  }

  /**
   * Copy text to the system clipboard through the host (wl-copy).
   * QtWebEngine blocks navigator.clipboard, so the launcher routes clipboard
   * writes to the loopback server; falls back to navigator in the dev harness.
   */
  public async copyToClipboard(text: string): Promise<boolean> {
    if (this.hostReady) {
      try { await this.postToHost('copy_to_clipboard', { text }, 5000); return true; }
      catch (e) { console.warn('[bridge] copyToClipboard failed:', e); return false; }
    }
    try { await navigator.clipboard?.writeText(text); return true; } catch { return false; }
  }

  /**
   * Read text from the system clipboard through the host (wl-paste).
   * QtWebEngine blocks navigator.clipboard, so the launcher routes clipboard
   * reads to the loopback server; falls back to navigator in the dev harness.
   */
  public async readFromClipboard(): Promise<string> {
    if (this.hostReady) {
      try {
        const res: any = await this.postToHost('read_from_clipboard', {}, 5000);
        return res?.text ?? '';
      } catch (e) {
        console.warn('[bridge] readFromClipboard failed:', e);
      }
    }
    try {
      return (await navigator.clipboard?.readText()) || '';
    } catch {
      return '';
    }
  }

  /** Batched mtime probe: returns { path: mtimeMs } (0 for missing paths). */
  public statFiles(paths: string[], dirs: string[] = []): Promise<Record<string, number>> {
    return this.postToHost('stat_files', { paths, dirs }, 8000);
  }

  /** Recursive, ranked name search under `root` (Nautilus-style). */
  public searchFiles(root: string, query: string, limit = 300): Promise<Array<{ name: string; path: string; isDir: boolean; size: number; relPath: string; depth: number }>> {
    return this.postToHost('search_files', { root, query, limit }, 15000);
  }

  /** (Re)point the host inotify watcher at an explicit, bounded dir set. */
  public watchPaths(dirs: string[]): Promise<{ ok: boolean }> {
    return this.postToHost('watch_paths', { dirs }, 5000);
  }

  /** Drain buffered filesystem events accumulated by the host watcher. */
  public fsDrain(): Promise<{ paths: string[] }> {
    return this.postToHost('fs_drain', {}, 5000);
  }

  public webSearch(query: string): Promise<Array<{ title: string; url: string; content?: string }>> {
    return this.postToHost('web_search', { query });
  }

  public fetchUrl(url: string): Promise<{ url: string; text: string }> {
    return this.postToHost('fetch_url', { url });
  }

  public checkSearxStatus(): Promise<{ running: boolean }> {
    return this.postToHost('searxng_status');
  }

  public startSearx(): Promise<{ success: boolean }> {
    return this.postToHost('searxng_start');
  }

  public setWorkspaceStartupState(enabled: boolean): Promise<{ enabled: boolean }> {
    return this.postToHost('workspace_startup_state', { enabled });
  }

  /**
   * Mirror the durable store blob to the host (quickshell loopback server
   * writes ~/.local/share/hyprcandy/agent-state.json; the GJS host ignores
   * unknown actions). Fire-in-foreground promise; callers swallow errors.
   */
  public storePersist(payload: string): Promise<{ ok: boolean }> {
    return this.postToHost('store_persist', payload, 8000);
  }

  /**
   * Take a screenshot using grim (Wayland) and return the saved file path.
   * @param region Optional region string "x,y,w,h"  (passed directly to grim -g)
   */
  public takeScreenshot(region?: string): Promise<{ path: string; filename: string }> {
    return this.postToHost('take_screenshot', region ? { region } : {});
  }
  /**
   * POST to the local Python runtime server (http://127.0.0.1:17900/).
   * Falls back to direct fetch when not behind GJS (dev mode).
   * GJS proxies these via the 'runtime_request' bridge action.
   */
  public async runtimeRequest(endpoint: string, payload: any = {}, method: 'GET' | 'POST' | 'DELETE' = 'POST', timeoutMs = 30000): Promise<any> {
    const url = `http://127.0.0.1:17900${endpoint.startsWith('/') ? endpoint : '/' + endpoint}`;
    if (this.hostReady) {
      return this.postToHost('runtime_request', { url, method, payload }, timeoutMs);
    }
    // Dev fallback: direct fetch
    const options: RequestInit = { method, headers: { 'Content-Type': 'application/json' } };
    if (method === 'POST') options.body = JSON.stringify(payload);
    const res = await fetch(url, options);
    if (!res.ok) throw new Error(`Runtime request failed: ${res.status}`);
    return res.json();
  }

  // ── Ollama Local Engine APIs ──────────────────────────────────────────────
  public async getOllamaStatus(): Promise<{ online: boolean; version?: string; host?: string; error?: string }> {
    try {
      return await this.runtimeRequest('/api/ollama/status', {}, 'GET');
    } catch (e: any) {
      return { online: false, error: e?.message || 'Failed to connect to runtime' };
    }
  }

  // "error" is the service script's stderr: why a start was refused (port held by another user's
  // unit, sudo needs a password, ollama's own bind message). Callers that ignore it make a refused
  // start look like a button that does nothing.
  public async setOllamaService(action: 'start' | 'stop' | 'toggle'): Promise<{ status: string; error?: string; returncode?: number }> {
    return this.runtimeRequest(`/api/ollama/service/${action}`, {}, 'POST');
  }

  public async getOllamaModels(): Promise<{ models: Array<any>; error?: string }> {
    try {
      return await this.runtimeRequest('/api/ollama/models', {}, 'GET');
    } catch (e: any) {
      return { models: [], error: e?.message || 'Failed to list Ollama models' };
    }
  }

  public async getOllamaLibrary(query: string = ''): Promise<{ models: Array<{ id: string; name: string; desc: string; tags?: string[] }> }> {
    try {
      const q = query.trim() ? `?q=${encodeURIComponent(query.trim())}` : '';
      return await this.runtimeRequest(`/api/ollama/library${q}`, {}, 'GET');
    } catch (e: any) {
      return { models: [] };
    }
  }

  public async pullOllamaModel(model: string): Promise<{ task_id: string }> {
    return this.runtimeRequest('/api/ollama/pull', { model }, 'POST');
  }

  public async getOllamaPullStatus(taskId: string): Promise<{ done: boolean; percent: number; status: string; error?: string }> {
    return this.runtimeRequest(`/api/ollama/pull/status/${taskId}`, {}, 'GET');
  }

  public async deleteOllamaModel(model: string): Promise<{ status: string; error?: string }> {
    return this.runtimeRequest('/api/ollama/delete', { model }, 'POST');
  }

  public async getAISettings(): Promise<any> {
    return this.runtimeRequest('/api/settings/ai', {}, 'GET');
  }

  public async updateAISettings(settings: any): Promise<any> {
    return this.runtimeRequest('/api/settings/ai', settings, 'POST');
  }

  /**
   * Open a URL in the system browser via GJS (xdg-open).
   * Used for the Pro checkout link in the Cloud tab.
   */
  public openExternalUrl(url: string): void {
    if (this.hostReady) {
      this.postToHost('open_external_url', { url }).catch(() => {});
    } else {
      window.open(url, '_blank', 'noopener');
    }
  }

  /**
   * Fire-and-forget: notify GJS that the local model/server status has changed.
   * @param running   true = server is up with a loaded model, false = stopped/idle
   * @param modelName optional model name string for logging
   */
  public notifyModelStatus(running: boolean, modelName?: string): void {
    const envelope = JSON.stringify({
      action: 'model_status_update',
      payload: { running, modelName: modelName || '' },
    });
    if (this.hostReady) {
      try {
        (window as any).webkit.messageHandlers.agent.postMessage(envelope);
      } catch (_) { /* best-effort, no reply expected */ }
    }
  }

  /**
   * Store a credential securely via GJS CredentialsManager (GNOME Secrets / libsecret 1).
   * Falls back to localStorage in dev mode.
   */
  public async storeSecret(account: string, secret: string, service = 'hyprcandy_byok'): Promise<boolean> {
    if (this.hostReady) {
      try {
        const res = await this.postToHost('secret_store', { service, account, secret });
        return !!res?.ok;
      } catch (e) {
        console.warn('[bridge] storeSecret failed:', e);
        return false;
      }
    }
    try {
      localStorage.setItem(`secret_${service}_${account}`, secret);
      return true;
    } catch {
      return false;
    }
  }

  /**
   * Retrieve a credential securely via GJS CredentialsManager (GNOME Secrets / libsecret 1).
   * Falls back to localStorage in dev mode.
   */
  public async lookupSecret(account: string, service = 'hyprcandy_byok'): Promise<string | null> {
    if (this.hostReady) {
      try {
        const res = await this.postToHost('secret_lookup', { service, account });
        return res?.secret || null;
      } catch (e) {
        console.warn('[bridge] lookupSecret failed:', e);
        return null;
      }
    }
    try {
      return localStorage.getItem(`secret_${service}_${account}`);
    } catch {
      return null;
    }
  }

  /**
   * Delete a credential securely via GJS CredentialsManager (GNOME Secrets / libsecret 1).
   */
  public async clearSecret(account: string, service = 'hyprcandy_byok'): Promise<boolean> {
    if (this.hostReady) {
      try {
        const res = await this.postToHost('secret_clear', { service, account });
        return !!res?.ok;
      } catch (e) {
        console.warn('[bridge] clearSecret failed:', e);
        return false;
      }
    }
    try {
      localStorage.removeItem(`secret_${service}_${account}`);
      return true;
    } catch {
      return false;
    }
  }

  /* ── PTY / embedded terminal ─────────────────────────────────────────── */

  /**
   * Spawn a new PTY shell session. Returns the opaque sessionId used by all
   * subsequent pty_* actions and the SSE stream URL.
   */
  public ptySpawn(opts?: { cwd?: string; cols?: number; rows?: number }): Promise<{ sessionId: string }> {
    return this.postToHost('pty_spawn', opts || {}, 10000);
  }

  /** Send keystrokes / data to the PTY master. */
  public ptyWrite(sessionId: string, data: string): Promise<{ ok: boolean }> {
    return this.postToHost('pty_write', { sessionId, data }, 5000);
  }

  /** Notify the shell of a terminal resize. */
  public ptyResize(sessionId: string, cols: number, rows: number): Promise<{ ok: boolean }> {
    return this.postToHost('pty_resize', { sessionId, cols, rows }, 5000);
  }

  /** Kill the PTY session. */
  public ptyKill(sessionId: string): Promise<{ ok: boolean }> {
    return this.postToHost('pty_kill', { sessionId }, 5000);
  }

  /**
   * Build the SSE stream URL for a PTY session. The bridge token is embedded
   * as a query parameter (the SSE GET cannot carry custom headers).
   */
  public getPtyStreamUrl(sessionId: string): string {
    const token = (window as any).__HC_BRIDGE_TOKEN || '';
    return `/pty/stream?id=${encodeURIComponent(sessionId)}&token=${encodeURIComponent(token)}`;
  }
} // end class AgentBridge

export const bridge = new AgentBridge();
