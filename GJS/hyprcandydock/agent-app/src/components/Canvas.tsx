import React, { useCallback, useEffect, useRef, useState } from 'react';
import Editor, { DiffEditor } from '@monaco-editor/react';
import {
  Music,
  FolderOpen,
  FilePlus,
  Sparkles,
  Check,
  X,
  GitCompare,
  RotateCcw,
  Lock,
  ChevronUp,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  FileCode,
  ExternalLink,
  AlertTriangle,
  Code2,
  Eye,
  Globe,
} from 'lucide-react';
import { useStoreSelector, storeActions, getStore } from '../store';
import { MediaGallery } from './MediaGallery';
import { WebPreview } from './WebPreview';
import { bridge } from '../bridge';
import { registerMonacoThemes, applyMatugenThemeNow } from '../utils/monacoThemes';
import { registerCustomLanguages, attachDiagnostics } from '../utils/monacoLanguages';
import { getMediaUrl } from '../utils/media';
import { setEditorCopy } from '../utils/editorClipboard';
import './office/office.css';

// Lazy-load optional heavy canvas renderers (office/PDF/markdown+mermaid) so
// they only enter memory when the user actually opens a matching tab.
const MarkdownPreview = React.lazy(() => import('./MarkdownPreview').then(m => ({ default: m.MarkdownPreview })));
const DocumentCanvas = React.lazy(() => import('./office/DocumentCanvas').then(m => ({ default: m.DocumentCanvas })));
const SpreadsheetCanvas = React.lazy(() => import('./office/SpreadsheetCanvas').then(m => ({ default: m.SpreadsheetCanvas })));
const PdfCanvas = React.lazy(() => import('./office/PdfCanvas').then(m => ({ default: m.PdfCanvas })));

/**
 * Find-widget carry + cross-file navigation.
 *
 * The active pane's editor is remounted on every tab switch, so Monaco tears
 * its find/replace widget down with the old instance. We snapshot the widget
 * state live (search term, replace term, the matchCase/wholeWord/isRegex/
 * preserveCase toggles, and whether the replace row was shown) and silently
 * re-open it on the next code/markdown editor mount, so the widget appears to
 * stay open as you move between files — even with non-code canvases in between
 * — until you explicitly close it (a real close clears the carry). Editor
 * teardown disposes the find state without firing a close event, so switching
 * does NOT clear it.
 *
 * Ctrl+Alt+Down / Ctrl+Alt+Up additionally cycle to the next/previous open
 * code/markdown tab that CONTAINS the current term (a targeted find-across-
 * files), reusing the same carry to re-open find there. Monaco's find
 * controller is a stable-but-internal contribution API (no public typing in
 * @monaco-editor/react), hence the `any` casts.
 */
type CarriedFind = {
  searchTerm: string; replaceTerm: string;
  caseSensitive: boolean; wholeWord: boolean; isRegex: boolean; preserveCase: boolean;
  replaceRevealed: boolean;
};
let carriedFind: CarriedFind | null = null;

// ═════════════════════════════════════════════════════════════════════════════
// Inline ghost-text completions (Monaco InlineCompletionsProvider)
//
// Opt-in (store.inlineCompletionsEnabled) and inert until a completion provider
// + key are configured. Requests are routed through the local Python runtime
// (/api/byok/complete) so the embedded WebEngine never trips provider CORS. The
// efficiency safeguards live here: a ~350ms debounce that Monaco's
// CancellationToken aborts on the next keystroke, a minimum-context gate, a
// hard max_tokens cap with stop sequences, n=1 (single item), and a small LRU
// keyed on the FIM window to dedupe re-fires.
// ═════════════════════════════════════════════════════════════════════════════
const INLINE_FIM_PREFIX = 1500;   // chars of context before the cursor
const INLINE_FIM_SUFFIX = 1000;   // chars of context after the cursor
const INLINE_MIN_PREFIX = 12;     // don't fire on a near-empty prefix
const INLINE_DEBOUNCE_MS = 350;
const INLINE_MAX_TOKENS = 256;  // generous ceiling; the model's EOS + stop
                                // sequences end it early, this only backstops
const INLINE_CACHE_MAX = 64;
// Client-side guardrail for the raised ceiling: some providers honor `stop`
// imperfectly, so bound the result here too — a runaway must never dump a wall
// of ghost text onto the caret.
const INLINE_MAX_LINES = 12;
const INLINE_MAX_CHARS = 600;

// Next-edit jump hints (opt-in companion to ghost text): a separate, idle-
// debounced call asks the model which nearby line most likely needs the next
// edit. Window is generous but bounded; the reply is a tiny line directive.
const JUMP_WINDOW_LINES = 40;   // +/- lines around the caret sent numbered
const JUMP_DEBOUNCE_MS = 700;   // longer than the completion debounce (idle)
const JUMP_MAX_TOKENS = 8;      // just enough for "JUMP:<line>"

const INLINE_LANGUAGES = [
  'typescript', 'javascript', 'typescriptreact', 'javascriptreact', 'json', 'jsonc',
  'python', 'cpp', 'c', 'csharp', 'java', 'go', 'rust', 'ruby', 'php', 'swift',
  'kotlin', 'dart', 'scala', 'r', 'sql', 'bash', 'shell', 'zsh', 'html', 'xml',
  'css', 'scss', 'less', 'yaml', 'toml', 'ini', 'dockerfile', 'markdown', 'qml', 'lua',
];

const completionCache = new Map<string, string>();
function cacheGet(k: string): string | undefined {
  if (!completionCache.has(k)) return undefined;
  const v = completionCache.get(k)!;
  completionCache.delete(k); completionCache.set(k, v); // refresh recency
  return v;
}
function cacheSet(k: string, v: string) {
  if (completionCache.has(k)) completionCache.delete(k);
  completionCache.set(k, v);
  if (completionCache.size > INLINE_CACHE_MAX) {
    const oldest = completionCache.keys().next().value;
    if (oldest !== undefined) completionCache.delete(oldest);
  }
}
function fnv(s: string): string {
  let h = 2166136261;
  for (let i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); }
  return (h >>> 0).toString(36);
}
function stopSequencesFor(lang: string): string[] {
  const stops = ['\n\n', '```'];
  if (lang === 'python' || lang === 'yaml' || lang === 'bash' || lang === 'shell' || lang === 'zsh' || lang === 'ruby' || lang === 'r') stops.push('#');
  else stops.push('//');
  return stops;
}
function buildFimPrompt(prefix: string, suffix: string): string {
  return `Context before the cursor:\n\`\`\`\n${prefix}\n\`\`\`\n\nContext after the cursor:\n\`\`\`\n${suffix}\n\`\`\`\n\nContinue exactly at the cursor. Return ONLY the code/text to insert (no fences, no commentary, do not repeat the surrounding code).`;
}

// Models often echo text that already surrounds the caret — repeating the token
// just before it, or re-emitting the rest of the line after it (the `png""`
// double-quote case). Inserting that verbatim yields a duplicate, so trim the
// longest leading echo (a suffix of `prefix` that starts `text`) and the longest
// trailing echo (a prefix of `suffix` that ends `text`). If nothing new remains
// the completion was a pure echo and we drop it.
function dedupeCompletion(text: string, prefix: string, suffix: string): string {
  if (!text) return text;
  let t = text;
  const lead = Math.min(prefix.length, t.length);
  for (let len = lead; len > 0; len--) {
    if (t.startsWith(prefix.slice(-len))) { t = t.slice(len); break; }
  }
  const trail = Math.min(suffix.length, t.length);
  for (let len = trail; len > 0; len--) {
    if (t.endsWith(suffix.slice(0, len))) { t = t.slice(0, t.length - len); break; }
  }
  return t;
}

// Bound a completion client-side. The stop sequences already ask the model to
// halt at a blank line / code fence, but providers don't always honor them, so
// enforce the same boundaries plus a hard line/char cap here. Applied before
// caching so both the fresh and cache-hit paths stay bounded.
function trimInlineCompletion(text: string): string {
  if (!text) return text;
  let t = text.replace(/\r\n/g, '\n');
  const blank = t.indexOf('\n\n');
  if (blank !== -1) t = t.slice(0, blank);
  const fence = t.indexOf('```');
  if (fence !== -1) t = t.slice(0, fence);
  const lines = t.split('\n');
  if (lines.length > INLINE_MAX_LINES) t = lines.slice(0, INLINE_MAX_LINES).join('\n');
  if (t.length > INLINE_MAX_CHARS) t = t.slice(0, INLINE_MAX_CHARS);
  return t;
}

// Ask the model to name the single nearby line most likely to need the NEXT
// edit. We hand it a line-numbered window so "line" is an absolute editor line
// it can reference directly; the reply is a one-token directive we parse below.
function buildJumpPrompt(numbered: string, caretLine: number): string {
  return `Here is a slice of the file with line numbers (each row is "LINE|content"). The caret is at line ${caretLine}.\n\`\`\`\n${numbered}\`\`\`\n\nReply with ONLY one line: "JUMP:<line>" naming the single line number (one of those shown) that most likely needs the NEXT edit given where the caret is, or "NONE" if no other line is an obvious follow-up. No prose, no explanation.`;
}

// Pull a target line out of the model reply. Accept "JUMP:<n>" or a bare
// leading integer; reject anything out of the shown window or equal to the
// caret line (a jump to where you already are is a no-op we don't surface).
function parseJumpLine(text: string, lo: number, hi: number, caretLine: number): number | null {
  if (!text) return null;
  let n: number | null = null;
  const m = text.match(/JUMP:\s*(\d+)/i);
  if (m) n = parseInt(m[1], 10);
  else { const b = text.trim().match(/^(\d+)/); if (b) n = parseInt(b[1], 10); }
  if (n == null || Number.isNaN(n)) return null;
  if (n < lo || n > hi || n === caretLine) return null;
  return n;
}

let inlineProviderRegistered = false;
// The boot path (App.tsx) only re-hydrates the *chat* provider's key into the
// store + server. A completions-only provider (e.g. Cerebras) is otherwise
// invisible after a reload, and the runtime server keeps keys in memory only
// (wiped on every restart). So we hydrate the completion key from libsecret on
// demand and send it in the request body — mirroring how chat rides its key.
let inlineKeyCache: { providerId: string; apiKey: string } | null = null;

// Shared provider/model/key resolution for both ghost text and jump hints.
// Falls back to libsecret (the runtime server keeps keys in memory only, so a
// completions-only provider is invisible to the store after a reload).
async function resolveCompletionAuth(): Promise<{ providerId: string; model: string; apiKey: string } | null> {
  const s = getStore();
  const providerId = s.completionsProvider;
  if (!providerId) return null;
  let apiKey: string = s.byokKeys[providerId] || '';
  if (!apiKey) {
    if (inlineKeyCache && inlineKeyCache.providerId === providerId) {
      apiKey = inlineKeyCache.apiKey;
    } else {
      try { const k = await bridge.lookupSecret(providerId); if (k) { apiKey = k; inlineKeyCache = { providerId, apiKey: k }; } } catch { /* noop */ }
    }
  }
  if (!apiKey) return null;
  return { providerId, model: s.completionsModel, apiKey };
}

// One tiny completion call that returns the model's raw "JUMP:<line>" reply
// (caller parses + validates against the window). Errors collapse to ''.
async function requestJumpText(numbered: string, caretLine: number): Promise<string> {
  const auth = await resolveCompletionAuth();
  if (!auth) return '';
  try {
    const res = await bridge.runtimeRequest('/api/byok/complete', {
      provider: auth.providerId,
      api_key: auth.apiKey,
      model: auth.model,
      prompt: buildJumpPrompt(numbered, caretLine),
      max_tokens: JUMP_MAX_TOKENS,
      stop: ['\n'],
    }, 'POST', 12000);
    return (res?.text || '').toString().trim();
  } catch {
    return '';
  }
}

function ensureInlineCompletions(monaco: any) {
  if (inlineProviderRegistered || !monaco?.languages?.registerInlineCompletionsProvider) return;
  inlineProviderRegistered = true;
  const provider = {
    provideInlineCompletions: async (model: any, position: any, _context: any, token: any) => {
      const empty = { items: [] as any[] };
      const s = getStore();
      if (!s.inlineCompletionsEnabled) return empty;
      const providerId = s.completionsProvider;
      if (!providerId) return empty;
      let apiKey: string = s.byokKeys[providerId] || '';
      if (!apiKey) {
        if (inlineKeyCache && inlineKeyCache.providerId === providerId) {
          apiKey = inlineKeyCache.apiKey;
        } else {
          try { const k = await bridge.lookupSecret(providerId); if (k) { apiKey = k; inlineKeyCache = { providerId, apiKey: k }; } } catch { /* noop */ }
        }
      }
      if (!apiKey) return empty;

      const full = model.getValue() as string;
      const offset = model.getOffsetAt(position);
      const prefix = full.slice(Math.max(0, offset - INLINE_FIM_PREFIX), offset);
      const suffix = full.slice(offset, offset + INLINE_FIM_SUFFIX);
      // Minimum-context gate: need a little real content before the caret.
      if (prefix.trim().length < INLINE_MIN_PREFIX) return empty;
      const lineContent: string = model.getLineContent(position.lineNumber);
      if (!lineContent.trim()) return empty;

      const lang: string = model.getLanguageId();
      const cacheKey = `${providerId}|${s.completionsModel}|${lang}|${fnv(prefix.slice(-160))}|${fnv(suffix.slice(0, 60))}`;
      const cached = cacheGet(cacheKey);
      if (cached !== undefined) {
        if (!cached) return empty;
        const dedupedCached = dedupeCompletion(cached, prefix, suffix);
        if (!dedupedCached.trim()) return empty;
        return { items: [{ insertText: dedupedCached, range: new monaco.Range(position.lineNumber, position.column, position.lineNumber, position.column) }] };
      }

      // Standard Monaco behaviour: the editor already debounces inline-completion
      // requests and cancels any superseded one through `token`, so we fire the
      // request immediately instead of adding our own delay. Re-check the store
      // gate in case the user toggled completions off or switched provider.
      if (token.isCancellationRequested) return empty;
      const s2 = getStore();
      if (!s2.inlineCompletionsEnabled || s2.completionsProvider !== providerId) return empty;

      const fimPrompt = buildFimPrompt(prefix, suffix);
      const requestCompletion = async (modelId: string): Promise<string> => {
        const res = await bridge.runtimeRequest('/api/byok/complete', {
          provider: providerId,
          api_key: apiKey,
          model: modelId,
          prompt: fimPrompt,
          max_tokens: INLINE_MAX_TOKENS,
          stop: stopSequencesFor(lang),
        }, 'POST', 12000);
        return (res?.text || '').toString().trim();
      };

      let text = '';
      let lastErr = '';
      try {
        text = await requestCompletion(s2.completionsModel || '');
      } catch (e: any) {
        lastErr = String(e?.message || e);
      }
      // Self-heal: if the chosen model errored (a stale id for this provider) OR
      // returned nothing (e.g. a chat model that won't do completions), retry once
      // with the provider's known-good coder default so ghost text still works.
      if ((lastErr || !text) && s2.completionsModel) {
        try {
          const fb = await requestCompletion('');
          if (fb) { text = fb; lastErr = ''; }
        } catch (e2: any) {
          if (!text) lastErr = String(e2?.message || e2);
        }
      }
      if (lastErr) {
        // Surface the failure in devtools so a silent no-suggestion is diagnosable.
        console.warn('[inline-completion]', providerId, s2.completionsModel, '->', lastErr);
        cacheSet(cacheKey, ''); // brief negative cache so a dead provider doesn't refire per keystroke
        return empty;
      }
      if (token.isCancellationRequested) return empty;
      text = trimInlineCompletion(text);
      cacheSet(cacheKey, text);
      if (!text) return empty;
      // Insert at the caret (collapsed range) rather than overwriting the current
      // word — the model returns a pure continuation, and a word range can net to
      // an empty diff (model echoing the last token) which Monaco then hides.
      // Strip any leading/trailing echo of existing text first so accepting never
      // duplicates what's already there.
      const deduped = dedupeCompletion(text, prefix, suffix);
      if (!deduped.trim()) return empty;
      return { items: [{ insertText: deduped, range: new monaco.Range(position.lineNumber, position.column, position.lineNumber, position.column) }] };
    },
  };
  for (const lang of INLINE_LANGUAGES) {
    try { monaco.languages.registerInlineCompletionsProvider(lang, provider); } catch { /* noop */ }
  }
}

function jumpToPaneWithTerm(currentPaneId: string, term: string, direction: 1 | -1) {
  if (!term) return;
  const panes = getStore().panes.filter(p => p.type === 'code' || p.type === 'markdown');
  const idx = panes.findIndex(p => p.id === currentPaneId);
  if (idx === -1 || panes.length < 2) return;
  const needle = term.toLowerCase();
  for (let step = 1; step < panes.length; step++) {
    const rawIdx = (idx + direction * step) % panes.length;
    const next = panes[(rawIdx + panes.length) % panes.length];
    if (next.content.toLowerCase().includes(needle)) {
      // carriedFind already holds the live term/options; the target's mount
      // re-opens the widget from it. Just move focus to the matching pane.
      storeActions.setActivePane(next.id);
      return;
    }
  }
}

function registerFindWidgetCrossFileNav(editor: any, monaco: any, paneId: string) {
  const controller = editor.getContribution?.('editor.contrib.findController');
  const state = controller && typeof controller.getState === 'function' ? controller.getState() : null;
  if (!controller || !state) return;

  const readCarry = (): CarriedFind => ({
    searchTerm: state.searchString || '',
    replaceTerm: state.replaceString || '',
    caseSensitive: !!state.matchCase,
    wholeWord: !!state.wholeWord,
    isRegex: !!state.isRegex,
    preserveCase: !!state.preserveCase,
    replaceRevealed: !!state.isReplaceRevealed,
  });

  // Re-open the carried widget on a plain tab switch (no keybind needed). Order
  // matters: controller.start() CONSTRUCTS/reveals the find widget, and the
  // widget only pushes state into its visible fields on a searchString change
  // event it receives AFTER it exists. So reveal first, then set the terms —
  // setting them before start() computed the match count but left the input
  // blank. Two short attempts cover a freshly-mounted editor not being ready on
  // the first pass; both no-op once the widget is already revealed.
  if (carriedFind) {
    const reopen = () => {
      const cf = carriedFind;
      if (!cf || state.isRevealed) return;
      try {
        controller.start({
          forceRevealReplace: cf.replaceRevealed,
          seedSearchStringFromSelection: 'none',
          seedSearchStringFromNonEmptySelection: false,
          shouldFocus: 1, shouldAnimate: false, updateSearchScope: false, loop: true,
        });
        // Widget now exists and is visible — populate the fields so the carried
        // search/replace text actually shows (not just the match count).
        state.change({
          searchString: cf.searchTerm,
          replaceString: cf.replaceTerm,
          matchCase: cf.caseSensitive, wholeWord: cf.wholeWord,
          isRegex: cf.isRegex, preserveCase: cf.preserveCase,
          isReplaceRevealed: cf.replaceRevealed,
        }, false, false);
      } catch { /* degrade silently */ }
    };
    setTimeout(reopen, 40);
    setTimeout(reopen, 160);
  }

  // Keep the carry current while the widget is open; drop it on an intentional
  // close (a change event that toggles isRevealed off). Non-reveal events while
  // hidden are ignored so nothing nulls the carry by accident.
  let sub: any = null;
  try {
    sub = state.onFindReplaceStateChange((e: any) => {
      try {
        if (state.isRevealed) carriedFind = readCarry();
        else if (e && e.isRevealed) carriedFind = null;
      } catch { /* noop */ }
    });
  } catch { /* internal API drift */ }
  try { editor.onDidDispose(() => { try { sub?.dispose?.(); } catch { /* noop */ } }); } catch { /* noop */ }

  const currentTerm = () => { try { return state.searchString || ''; } catch { return ''; } };
  editor.addCommand(monaco.KeyMod.CtrlCmd | monaco.KeyMod.Alt | monaco.KeyCode.DownArrow, () => {
    jumpToPaneWithTerm(paneId, currentTerm(), 1);
  });
  editor.addCommand(monaco.KeyMod.CtrlCmd | monaco.KeyMod.Alt | monaco.KeyCode.UpArrow, () => {
    jumpToPaneWithTerm(paneId, currentTerm(), -1);
  });
}

/** Toolbar shown above the editor when the open file has a pending write_file
 * edit awaiting review — lets the user flip to a diff view and keep/undo
 * either this file or every pending file at once, with change-jumping arrows. */
const PendingEditToolbar: React.FC<{
  path: string; additions: number; deletions: number; pendingCount: number;
  diffView: boolean; onToggleDiff: () => void;
  onPrevChange?: () => void; onNextChange?: () => void;
}> = ({ path, additions, deletions, pendingCount, diffView, onToggleDiff, onPrevChange, onNextChange }) => (
  <div className="canvas-pending-toolbar">
    <div className="canvas-pending-toolbar-info">
      <span className="canvas-pending-badge">Pending change</span>
      <span className="diff-card-stat-add">+{additions}</span>
      <span className="diff-card-stat-del">-{deletions}</span>
    </div>
    <div className="canvas-pending-toolbar-actions">
      {diffView && (
        <div className="canvas-diff-nav-btns" style={{ display: 'inline-flex', alignItems: 'center', gap: '2px', marginRight: '4px' }}>
          <button
            type="button"
            className="canvas-pending-btn"
            style={{ padding: '3px 6px' }}
            onClick={onPrevChange}
            title="Previous change (Up)"
          >
            <ChevronUp size={12} />
          </button>
          <button
            type="button"
            className="canvas-pending-btn"
            style={{ padding: '3px 6px' }}
            onClick={onNextChange}
            title="Next change (Down)"
          >
            <ChevronDown size={12} />
          </button>
        </div>
      )}
      <button type="button" className={`canvas-pending-btn ${diffView ? 'canvas-pending-btn-active' : ''}`} onClick={onToggleDiff} title="Toggle diff view">
        <GitCompare size={12} /> Diff
      </button>
      <button type="button" className="canvas-pending-btn canvas-pending-btn-reject" onClick={() => storeActions.rejectFile(path)} title="Undo this file">
        <X size={12} /> Undo
      </button>
      <button type="button" className="canvas-pending-btn canvas-pending-btn-accept" onClick={() => storeActions.acceptFile(path)} title="Keep this file">
        <Check size={12} /> Keep
      </button>
      {pendingCount > 1 && (
        <>
          <span className="canvas-pending-divider" />
          <button type="button" className="canvas-pending-btn canvas-pending-btn-reject" onClick={() => storeActions.rejectAllFiles()} title="Undo all pending files">
            <RotateCcw size={12} /> Undo all ({pendingCount})
          </button>
          <button type="button" className="canvas-pending-btn canvas-pending-btn-accept" onClick={() => storeActions.acceptAllFiles()} title="Keep all pending files">
            <Check size={12} /> Keep all ({pendingCount})
          </button>
        </>
      )}
    </div>
  </div>
);

/** Banner shown at the top of Canvas when files were modified by the agent
 * but the user is currently viewing a different, unmodified file. Lets them
 * navigate directly between the changed files like in standard IDEs. */
const ExternalChangedNavigatorBanner: React.FC<{
  pendingPaths: string[];
}> = ({ pendingPaths }) => {
  const [currentIndex, setCurrentIndex] = useState(0);
  if (!pendingPaths || pendingPaths.length === 0) return null;

  const validIndex = currentIndex >= pendingPaths.length ? 0 : currentIndex;
  const targetPath = pendingPaths[validIndex];
  const filename = targetPath.split('/').pop() || targetPath;

  const handlePrev = (e: React.MouseEvent) => {
    e.stopPropagation();
    setCurrentIndex(i => (i - 1 + pendingPaths.length) % pendingPaths.length);
  };

  const handleNext = (e: React.MouseEvent) => {
    e.stopPropagation();
    setCurrentIndex(i => (i + 1) % pendingPaths.length);
  };

  return (
    <div className="canvas-changed-nav-banner animate-fade-in">
      <div className="canvas-changed-nav-left">
        <FileCode size={13} color="var(--matugen-primary, #a0c9dc)" />
        <span className="canvas-changed-nav-label">
          Agent edited <strong>{pendingPaths.length} file{pendingPaths.length === 1 ? '' : 's'}</strong>:
        </span>
        <button
          type="button"
          className="canvas-changed-nav-target-btn"
          onClick={() => storeActions.openFileByPath(targetPath)}
          title={`Open ${targetPath} in canvas`}
        >
          {filename}
        </button>
      </div>

      <div className="canvas-changed-nav-actions">
        {pendingPaths.length > 1 && (
          <div className="canvas-changed-nav-arrows">
            <button
              type="button"
              className="canvas-changed-nav-btn"
              onClick={handlePrev}
              title="Previous edited file"
            >
              <ChevronLeft size={12} />
            </button>
            <span className="canvas-changed-nav-counter">
              {validIndex + 1}/{pendingPaths.length}
            </span>
            <button
              type="button"
              className="canvas-changed-nav-btn"
              onClick={handleNext}
              title="Next edited file"
            >
              <ChevronRight size={12} />
            </button>
          </div>
        )}
        <button
          type="button"
          className="canvas-changed-nav-btn canvas-changed-nav-open-btn"
          onClick={() => storeActions.openFileByPath(targetPath)}
          title="Jump to this file"
        >
          <ExternalLink size={11} /> Review
        </button>
      </div>
    </div>
  );
};

export const Canvas: React.FC = () => {
  // Selective subscription: Canvas/Monaco must not re-render on every chat
  // token (sessions update ~every 80ms while streaming) — only when the
  // slices it actually reads change.
  const store = useStoreSelector(s => ({
    panes: s.panes,
    activePaneId: s.activePaneId,
    pendingFiles: s.pendingFiles,
    projectPath: s.projectPath,
    monacoTheme: s.monacoTheme,
    sidebarVisible: s.sidebarVisible,
    chatVisible: s.chatVisible,
    terminalVisible: s.terminalVisible,
    modelManagerOpen: s.modelManagerOpen,
    profileOpen: s.profileOpen,
    memoryPanelOpen: s.memoryPanelOpen,
    editorFocusToken: s.editorFocusToken,
    editorFontFamily: s.editorFontFamily,
    editorFontSize: s.editorFontSize,
  }));
  const activePane = store.panes.find(p => p.id === store.activePaneId);
  const monacoRef = useRef<any>(null);
  const markerDispRef = useRef<any>(null);
  const editorRef = useRef<any>(null);
  const diffNavRef = useRef<any>(null);
  const externalApplyRef = useRef(false);
  const prevSyncPathRef = useRef<string | undefined>(undefined);
  const [diffView, setDiffView] = useState(false);

  // Stable change handler: a fresh closure every render makes the library
  // tear down/re-add its onDidChangeModelContent subscription on each commit,
  // which can drop a keystroke under rapid typing. Programmatic pushes from
  // the external-sync effect are flagged so they don't echo back into the
  // store as user edits (which would mark reloaded tabs dirty).
  const activePaneId = store.activePaneId;
  const handleEditChange = useCallback((val: string | undefined) => {
    if (externalApplyRef.current) return;
    if (activePaneId) storeActions.updatePaneContent(activePaneId, val || '');
  }, [activePaneId]);

  const pendingEdit = activePane?.path ? store.pendingFiles[activePane.path] : undefined;
  const pendingCount = Object.keys(store.pendingFiles).length;
  const otherPendingPaths = Object.keys(store.pendingFiles).filter(p => !activePane?.path || p !== activePane.path);

  // Diff view only makes sense while the file actually has a pending edit;
  // drop back to the normal editor the moment it's kept/undone.
  useEffect(() => { if (!pendingEdit) setDiffView(false); }, [pendingEdit]);

  // Re-apply the matugen Monaco theme whenever GJS pushes new wallpaper
  // colors. Registered once for Canvas's whole lifetime (not per tab
  // switch) — bundling this with the keydown effect above meant every tab
  // switch briefly tore down and re-added this listener, and a theme_update
  // landing in that gap would be silently missed, leaving Monaco stuck on
  // whatever (possibly fallback) colors it mounted with.
  useEffect(() => {
    const onThemeRefresh = () => {
      if (monacoRef.current) applyMatugenThemeNow(monacoRef.current);
    };
    window.addEventListener('matugen_theme_changed', onThemeRefresh);
    return () => window.removeEventListener('matugen_theme_changed', onThemeRefresh);
  }, []);

  // Dispose the active editor's marker listener when Canvas itself unmounts.
  // Per-tab remounts dispose the previous listener inside onMount below.
  useEffect(() => () => {
    try { markerDispRef.current?.dispose(); } catch { /* noop */ }
    markerDispRef.current = null;
  }, []);

  // Clean up cached Monaco models when their tabs are closed
  useEffect(() => {
    if (!monacoRef.current) return;
    try {
      // Untitled panes have no disk path; their models live under the same
      // synthetic inmemory URI the Editor path prop uses, so keep them alive
      // while the tab is open (disposing them blanks the canvas mid-edit).
      // The URI MUST be `inmemory:///untitled/<id>` (empty authority): with
      // two slashes `untitled` parses as the AUTHORITY and uri.path becomes
      // `/<id>`, which never matches this retention set — every panes update
      // (paste, keystroke, view-state save) then disposed the live model.
      const openPaths = new Set(store.panes.map(p => p.path || `/untitled/${p.id}`).filter(Boolean));
      const models = monacoRef.current.editor.getModels();
      for (const m of models) {
        if (!m || m.isDisposed?.()) continue;
        const uri = m.uri;
        if (uri && (uri.scheme === 'file' || uri.scheme === 'inmemory')) {
          const p = uri.path;
          const fs = uri.fsPath;
          if (p && !openPaths.has(p) && (!fs || !openPaths.has(fs))) {
            m.dispose();
          }
        }
      }
    } catch { /* noop */ }
  }, [store.panes]);

  // Push EXTERNAL content reloads (reject / revert / re-open) into the mounted
  // editor imperatively. Typing is uncontrolled (defaultValue below) so the
  // library's full-document value-sync can't fire mid-keystroke and collapse
  // the selection to the end of the file. External reloads always set
  // isUnsaved=false while the user's edits set it true, so gating on
  // !isUnsaved applies only the former — and restoring the position keeps a
  // background refresh seamless instead of yanking the caret. Exception: when
  // the pane's path just changed (save-as / rename / tab switch) a cached
  // model can hold stale bytes; the store buffer must win even if dirty.
  useEffect(() => {
    const ap = activePane;
    if (!ap?.path) return;
    const ed = editorRef.current;
    if (!ed) return;
    let model: any;
    try { model = ed.getModel(); } catch { return; }
    if (!model || model.isDisposed?.()) return;
    const pathChanged = prevSyncPathRef.current !== ap.path;
    prevSyncPathRef.current = ap.path;
    if (ap.isUnsaved && !pathChanged) return;
    if (model.getValue() === ap.content) return;
    const pos = ed.getPosition();
    try {
      externalApplyRef.current = true;
      ed.setValue(ap.content);
      externalApplyRef.current = false;
      if (pos) { ed.setPosition(pos); ed.revealPositionInCenterIfOutsideViewport(pos); }
    } catch { externalApplyRef.current = false; /* editor torn down mid-switch */ }
  }, [activePane?.id, activePane?.path, activePane?.content, activePane?.isUnsaved]);

  // When the app window regains focus with nothing else focused (e.g. coming
  // back from another workspace), hand the caret to the open Monaco file so
  // it's immediately typeable. Guarded on activeElement so it never steals
  // focus from the chat box or any other active input.
  useEffect(() => {
    const refocusCanvas = () => {
      const ae = document.activeElement;
      if (!ae || ae === document.body || ae === document.documentElement) {
        try { editorRef.current?.focus(); } catch { /* noop */ }
      }
    };
    window.addEventListener('focus', refocusCanvas);
    return () => window.removeEventListener('focus', refocusCanvas);
  }, []);

  // Return focus to the active Monaco editor when sidebars (file explorer, chat),
  // terminal, or popups (model manager, profile, memory, password prompt) are hidden/closed,
  // even without mouse cursor movement.
  const claimEditorFocus = () => {
    const ed = editorRef.current;
    if (!ed) return;
    const doFocus = () => {
      try {
        const ae = document.activeElement as HTMLElement | null;
        if (ae && (ae.tagName === 'INPUT' || ae.tagName === 'TEXTAREA') && !ed.getDomNode()?.contains(ae)) {
          ae.blur();
        }
        ed.focus();
        const domNode = ed.getDomNode();
        const ta = domNode?.querySelector('textarea.inputarea') as HTMLTextAreaElement | null;
        if (ta) ta.focus({ preventScroll: true });
      } catch { /* noop */ }
    };
    doFocus();
    requestAnimationFrame(doFocus);
    [25, 60, 140, 280].forEach(d => setTimeout(doFocus, d));
  };

  const prevPanelStateRef = useRef({
    sidebar: store.sidebarVisible,
    chat: store.chatVisible,
    terminal: store.terminalVisible,
    modelManager: store.modelManagerOpen,
    profile: store.profileOpen,
    memory: store.memoryPanelOpen,
  });

  useEffect(() => {
    const prev = prevPanelStateRef.current;
    const current = {
      sidebar: store.sidebarVisible,
      chat: store.chatVisible,
      terminal: store.terminalVisible,
      modelManager: store.modelManagerOpen,
      profile: store.profileOpen,
      memory: store.memoryPanelOpen,
    };
    prevPanelStateRef.current = current;

    const anyClosed =
      (prev.sidebar && !current.sidebar) ||
      (prev.chat && !current.chat) ||
      (prev.terminal && !current.terminal) ||
      (prev.modelManager && !current.modelManager) ||
      (prev.profile && !current.profile) ||
      (prev.memory && !current.memory);

    if (anyClosed) {
      claimEditorFocus();
    }
  }, [
    store.sidebarVisible,
    store.chatVisible,
    store.terminalVisible,
    store.modelManagerOpen,
    store.profileOpen,
    store.memoryPanelOpen,
  ]);

  useEffect(() => {
    if (store.editorFocusToken > 0) {
      claimEditorFocus();
    }
  }, [store.editorFocusToken]);

  useEffect(() => {
    const onUndo = () => { editorRef.current?.focus(); editorRef.current?.trigger('menu', 'undo', null); };
    const onRedo = () => { editorRef.current?.focus(); editorRef.current?.trigger('menu', 'redo', null); };
    window.addEventListener('agent_editor_undo', onUndo);
    window.addEventListener('agent_editor_redo', onRedo);
    return () => {
      window.removeEventListener('agent_editor_undo', onUndo);
      window.removeEventListener('agent_editor_redo', onRedo);
    };
  }, []);

  if (!activePane) {
    return (
      <div className="canvas-empty-state animate-fade-in">
        <div className="canvas-empty-icon-wrap">
          <Sparkles size={36} color="var(--accent-cyan)" />
        </div>
        <h3 className="canvas-empty-title">HyprCandy Workspace</h3>
        <p className="canvas-empty-subtitle">
          Open a file or directory from the explorer, ask the agent to edit code, or create a new file to get started.
        </p>

        <div className="canvas-shortcuts-card">
          <div className="canvas-shortcut-row">
            <span className="shortcut-label">Open Folder</span>
            <kbd className="shortcut-key">Ctrl + O</kbd>
          </div>
          <div className="canvas-shortcut-row">
            <span className="shortcut-label">Save Current File</span>
            <kbd className="shortcut-key">Ctrl + S</kbd>
          </div>
          <div className="canvas-shortcut-row">
            <span className="shortcut-label">Toggle Files & Project</span>
            <kbd className="shortcut-key">Ctrl + 1</kbd>
          </div>
          <div className="canvas-shortcut-row">
            <span className="shortcut-label">Toggle Agent Chat</span>
            <kbd className="shortcut-key">Ctrl + 2</kbd>
          </div>
          <div className="canvas-shortcut-row">
            <span className="shortcut-label">Toggle Terminal</span>
            <kbd className="shortcut-key">Ctrl + 3</kbd>
          </div>
        </div>

        <div className="canvas-empty-actions">
          <button
            type="button"
            className="empty-action-btn"
            onClick={() => window.dispatchEvent(new CustomEvent('app:new-file-dialog'))}
          >
            <FilePlus size={14} />
            <span>New File</span>
          </button>
          <button
            type="button"
            className="empty-action-btn"
            onClick={() => storeActions.openPreview('', 'Web Preview')}
          >
            <Globe size={14} />
            <span>Web Preview</span>
          </button>
          <button
            type="button"
            className="empty-action-btn"
            onClick={async () => {
              const picked = await bridge.openFileDialog({ directory: false });
              if (picked) storeActions.openFileByPath(picked);
            }}
          >
            <FolderOpen size={14} />
            <span>Open File...</span>
          </button>
        </div>
      </div>
    );
  }

  return (
    <div className="canvas-content-wrapper">
      {store.panes.map(pane => {
        const isActive = pane.id === store.activePaneId;
        if (!isActive) return null;

        if (pane.type === 'code' || pane.type === 'markdown') {
          const targetTheme = store.monacoTheme === 'matugen' || !store.monacoTheme ? 'matugen' : store.monacoTheme;
          const showDiff = !!pendingEdit && diffView;
          // Markdown tabs get a floating code/preview pill; the preview is a
          // read-only rendered view (Monaco unmounts, its model is retained).
          const isMarkdown = pane.type === 'markdown' || /\.(md|markdown)$/i.test(pane.path || pane.name || '');
          const showMdPreview = isMarkdown && !!pane.mdPreview && !showDiff;
          return (
            <div key={pane.id} className="canvas-editor-pane-wrap">
              {pendingEdit ? (
                <PendingEditToolbar
                  path={pane.path!}
                  additions={pendingEdit.additions}
                  deletions={pendingEdit.deletions}
                  pendingCount={pendingCount}
                  diffView={diffView}
                  onToggleDiff={() => setDiffView(v => !v)}
                  onPrevChange={() => diffNavRef.current?.previous()}
                  onNextChange={() => diffNavRef.current?.next()}
                />
              ) : otherPendingPaths.length > 0 ? (
                <ExternalChangedNavigatorBanner pendingPaths={otherPendingPaths} />
              ) : null}
              {pane.externalChanged && (
                <div className="canvas-external-conflict-banner animate-fade-in">
                  <AlertTriangle size={12} className="canvas-conflict-icon" />
                  <span className="canvas-conflict-text">This file was changed externally on disk.</span>
                  <div className="canvas-conflict-actions">
                    <button
                      type="button"
                      className="canvas-conflict-btn canvas-conflict-btn-overwrite"
                      onClick={() => storeActions.saveFile(pane.id)}
                      title="Overwrite disk with your current editor changes"
                    >
                      Overwrite Disk
                    </button>
                    <button
                      type="button"
                      className="canvas-conflict-btn canvas-conflict-btn-revert"
                      onClick={() => storeActions.reloadPaneFromDisk(pane.id)}
                      title="Discard editor changes and reload disk content"
                    >
                      Reload from Disk
                    </button>
                  </div>
                </div>
              )}
              {pane.isReadOnly && (
                <div className="canvas-readonly-banner animate-fade-in">
                  <Lock size={12} />
                  <span className="canvas-readonly-text">Read-only (outside home)</span>
                  <button
                    type="button"
                    className="canvas-readonly-unlock-btn"
                    onClick={() => {
                      if (pane.path) storeActions.openPasswordPrompt(pane.path, undefined, 'file', 'canvas');
                    }}
                  >
                    Unlock to Edit
                  </button>
                </div>
              )}
              <div className="canvas-editor-pane">
                {isMarkdown && !showDiff && (
                  <div className="md-preview-toggle" aria-label="Markdown view mode">
                    <button
                      type="button"
                      className={`md-preview-toggle-btn ${!pane.mdPreview ? 'md-preview-toggle-btn-active' : ''}`}
                      onClick={() => storeActions.setPaneMdPreview(pane.id, false)}
                      title="Code view"
                    >
                      <Code2 size={14} />
                    </button>
                    <button
                      type="button"
                      className={`md-preview-toggle-btn ${pane.mdPreview ? 'md-preview-toggle-btn-active' : ''}`}
                      onClick={() => storeActions.setPaneMdPreview(pane.id, true)}
                      title="Markdown preview"
                    >
                      <Eye size={14} />
                    </button>
                  </div>
                )}
                {showMdPreview ? (
                  <React.Suspense fallback={null}>
                    <MarkdownPreview content={pane.content} filePath={pane.path} />
                  </React.Suspense>
                ) : showDiff ? (
                  <DiffEditor
                    // Same dispose-race concern as DiffWidget: a repeated
                    // write_file to this same path while the diff view is
                    // open changes pendingEdit's content identity — key by
                    // its timestamp so that's a clean remount, not an
                    // in-place model swap.
                    key={`${pane.path}:${pendingEdit!.timestamp}`}
                    height="100%"
                    theme={targetTheme}
                    keepCurrentOriginalModel={true}
                    keepCurrentModifiedModel={true}
                    beforeMount={(monaco) => { registerMonacoThemes(monaco); registerCustomLanguages(monaco); monacoRef.current = monaco; }}
                    onMount={(diffEditor, monaco) => {
                      try {
                        diffNavRef.current = monaco.editor.createDiffNavigator(diffEditor, {
                          followsCaret: true,
                          ignoreCharChanges: true,
                        });
                      } catch { /* noop */ }
                    }}
                    language={pane.language || 'plaintext'}
                    original={pendingEdit!.oldContent}
                    modified={pane.content}
                    options={{
                      readOnly: true,
                      renderSideBySide: true,
                      minimap: { enabled: false },
                      fontSize: store.editorFontSize || 13,
                      fontFamily: `'${store.editorFontFamily || 'FantasqueSansM Nerd Font Mono'}', 'JetBrainsMono Nerd Font Mono', monospace`,
                      automaticLayout: true,
                      scrollBeyondLastLine: false,
                      accessibilitySupport: 'off',
                      experimentalGpuAcceleration: 'off',
                    }}
                  />
                ) : (
                  <Editor
                    height="100%"
                    path={pane.path || `inmemory:///untitled/${pane.id}`}
                    theme={targetTheme}
                    keepCurrentModel={true}
                    saveViewState={true}
                    beforeMount={(monaco) => { registerMonacoThemes(monaco); registerCustomLanguages(monaco); monacoRef.current = monaco; }}
                    onMount={(editor, monaco) => {
                      editorRef.current = editor;
                      // Explicitly force the correct theme only if changed.
                      try {
                        const current = (monaco.editor as any)._themeService?._theme?.themeName;
                        if (current !== targetTheme) {
                          monaco.editor.setTheme(targetTheme);
                        }
                      } catch (_) {
                        try { monaco.editor.setTheme(targetTheme); } catch (_) {}
                      }
                      // Bind Ctrl+S inside Monaco directly to trigger saveFile immediately
                      try {
                        editor.addCommand(monaco.KeyMod.CtrlCmd | monaco.KeyCode.KeyS, () => {
                          const currentVal = editor.getModel()?.getValue();
                          if (currentVal !== undefined && pane.id) {
                            storeActions.updatePaneContent(pane.id, currentVal);
                          }
                          if (pane.id) void storeActions.saveFile(pane.id);
                        });
                      } catch (_) {}
                      // ── Context-menu Paste ──────────────────────────────────
                      // Route through bridge.readFromClipboard() (wl-paste on
                      // Wayland via the loopback server, with xclip/xsel and
                      // navigator.clipboard fallbacks) because Qt WebEngine
                      // lets execCommand('paste') return empty and can block
                      // navigator.clipboard.readText() outside a native paste
                      // event. Feed the text into Monaco's core paste handler
                      // so auto-indent and multicursor stay intact.
                      try {
                        editor.addAction({
                          id: 'editor.action.clipboardPasteAction',
                          label: 'Paste',
                          run: async () => {
                            let text = '';
                            try { text = await bridge.readFromClipboard(); }
                            catch (_) {
                              try { text = await navigator.clipboard.readText(); }
                              catch (__) { try { document.execCommand('paste'); } catch (___) {} return; }
                            }
                            if (!text) return;
                            editor.focus();
                            editor.trigger('keyboard', 'paste', { text });
                          },
                        });
                      } catch (_) {}
                      // Live syntax markers for languages without a Monaco worker
                      // (Lua via luaparse, QML structural check); JSON/CSS/HTML/TS
                      // are validated by their own workers.
                      try { attachDiagnostics(monaco, editor); } catch (_) {}
                      // Register the opt-in ghost-text completion provider once.
                      // It reads the live store gate on every request, so it stays
                      // inert until the user enables inline completions + a key.
                      try { ensureInlineCompletions(monaco); } catch (_) {}

                      // ── Next-edit jump hints ───────────────────────────────
                      // Opt-in companion to ghost text. After an idle pause we ask
                      // the model which nearby line most likely needs the next edit;
                      // if it names another line we show a "Tab → L<n>" hint and bind
                      // Tab (via a gated context key) to JUMP the caret there — no
                      // insert — then re-trigger the inline completion so the ghost
                      // edit appears at the new location. Two-step: jump, then edit.
                      try {
                        const jumpCtx = editor.createContextKey<boolean>('hcJumpPending', false);
                        const jumpDeco = editor.createDecorationsCollection([]);
                        let pendingJumpLine: number | null = null;
                        let jumpTimer: ReturnType<typeof setTimeout> | null = null;
                        let jumpToken = 0;

                        const clearJumpHint = () => {
                          pendingJumpLine = null;
                          try { jumpDeco.set([]); } catch { /* noop */ }
                          jumpCtx.set(false);
                        };
                        const showJumpHint = (line: number) => {
                          const pos = editor.getPosition();
                          const model = editor.getModel();
                          if (!pos || !model) return;
                          pendingJumpLine = line;
                          try {
                            const maxCol = model.getLineMaxColumn(pos.lineNumber);
                            jumpDeco.set([{
                              range: new monaco.Range(pos.lineNumber, maxCol, pos.lineNumber, maxCol),
                              options: { after: { content: '  \u21B3 Tab \u2192 L' + line, inlineClassName: 'hc-jump-hint' } },
                            }]);
                          } catch { /* noop */ }
                          jumpCtx.set(true);
                        };
                        const firstNonBlankColumn = (ln: number): number => {
                          try {
                            const t: string = editor.getModel()!.getLineContent(ln);
                            const i = t.search(/\S/);
                            return i < 0 ? 1 : i + 1;
                          } catch { return 1; }
                        };
                        const inlineGhostVisible = (): boolean => {
                          try { return !!(editor as any)._contextKeyService?.getContextValue?.('inlineCompletionsVisible'); } catch { return false; }
                        };

                        const runJumpPredict = async (myToken: number) => {
                          const s = getStore();
                          if (!s.jumpSuggestionsEnabled || !s.inlineCompletionsEnabled) return;
                          const model = editor.getModel();
                          const pos = editor.getPosition();
                          if (!model || !pos) return;
                          const caretLine = pos.lineNumber;
                          const total = model.getLineCount();
                          const lo = Math.max(1, caretLine - JUMP_WINDOW_LINES);
                          const hi = Math.min(total, caretLine + JUMP_WINDOW_LINES);
                          let numbered = '';
                          for (let ln = lo; ln <= hi; ln++) {
                            try { numbered += ln + '|' + model.getLineContent(ln) + '\n'; } catch { /* noop */ }
                          }
                          if (!numbered.trim()) return;
                          const text = await requestJumpText(numbered, caretLine);
                          if (myToken !== jumpToken) return; // superseded by a newer edit
                          const line = parseJumpLine(text, lo, hi, caretLine);
                          if (!line) return;
                          const nowPos = editor.getPosition();
                          if (!nowPos || nowPos.lineNumber !== caretLine) return; // caret moved meanwhile
                          if (inlineGhostVisible()) return;
                          showJumpHint(line);
                        };

                        const scheduleJumpPredict = () => {
                          jumpToken++;
                          clearJumpHint();
                          if (jumpTimer) { clearTimeout(jumpTimer); jumpTimer = null; }
                          const s = getStore();
                          if (!s.jumpSuggestionsEnabled || !s.inlineCompletionsEnabled) return;
                          const myToken = jumpToken;
                          jumpTimer = setTimeout(() => { jumpTimer = null; void runJumpPredict(myToken); }, JUMP_DEBOUNCE_MS);
                        };

                        editor.addAction({
                          id: 'hc-jump-to-line',
                          label: 'Jump to suggested line',
                          keybindings: [monaco.KeyCode.Tab],
                          precondition: 'hcJumpPending',
                          run: () => {
                            const ln = pendingJumpLine;
                            clearJumpHint();
                            if (ln == null) return;
                            const col = firstNonBlankColumn(ln);
                            editor.setPosition({ lineNumber: ln, column: col });
                            editor.revealPositionInCenterIfOutsideViewport({ lineNumber: ln, column: col });
                            editor.focus();
                            try { editor.trigger('hc-jump', 'editor.action.inlineSuggest.trigger', {}); } catch { /* noop */ }
                          },
                        });

                        editor.onDidChangeModelContent(scheduleJumpPredict);
                        editor.onDidChangeCursorPosition(scheduleJumpPredict);

                        try {
                          editor.onDidDispose(() => {
                            jumpToken++;
                            if (jumpTimer) { clearTimeout(jumpTimer); jumpTimer = null; }
                            try { clearJumpHint(); jumpCtx.set(false); } catch { /* noop */ }
                          });
                        } catch { /* noop */ }
                      } catch { /* jump hints unavailable on this build */ }

                      // Mirror this file's error-marker state into the store so the
                      // tab + project tree can show a syntax-error badge. Only the
                      // active pane's editor is mounted, so one listener at a time.
                      try {
                        const model = editor.getModel();
                        if (model && pane.path) {
                          const p = pane.path;
                          const compute = () => {
                            try {
                              const ms = monaco.editor.getModelMarkers({ resource: model.uri });
                              const errSev = monaco.MarkerSeverity?.Error ?? 8;
                              storeActions.setFileError(p, ms.some((m: any) => m.severity === errSev));
                            } catch { /* noop */ }
                          };
                          try { markerDispRef.current?.dispose(); } catch { /* noop */ }
                          markerDispRef.current = monaco.editor.onDidChangeMarkers((uris: any[]) => {
                            if (uris.some(u => u && u.toString() === model.uri.toString())) compute();
                          });
                          compute();
                        }
                      } catch (_) {}

                      // Restore where you left off — Canvas unmounts/remounts a
                      // fresh editor on every tab switch (only the active pane
                      // renders). Force a synchronous layout() first: under
                      // automaticLayout the editor isn't measured yet at onMount,
                      // so a bare setScrollTop clamps to 0 (scrollBeyondLastLine
                      // is off) and the file lands at the top — the original bug.
                      // Apply the saved *scroll* before the caret so it resumes
                      // exactly where the user scrolled to even if they never
                      // moved the cursor (setPosition alone doesn't scroll); the
                      // caret is only centered when no offset was recorded. Re-
                      // assert on the next frame to survive the async ResizeObserver.
                      const restoreViewState = () => {
                        try {
                          editor.layout();
                          if (typeof pane.scrollTop === 'number') {
                            editor.setScrollTop(pane.scrollTop);
                          }
                          if (pane.cursorPosition) {
                            editor.setPosition(pane.cursorPosition);
                            if (typeof pane.scrollTop !== 'number') {
                              editor.revealPositionInCenter(pane.cursorPosition);
                            }
                          }
                        } catch { /* editor torn down mid-restore */ }
                      };
                      restoreViewState();
                      requestAnimationFrame(restoreViewState);
                      // Auto-focus the file on open / tab switch / workspace resume
                      // (each remounts the active pane's editor). Re-assert across
                      // the next frames because a new file also inserts a header tab
                      // whose re-render + Monaco re-layout can drop the caret. Focus
                      // only when the caret is nowhere (body) or already inside this
                      // editor. Files opened from the floating sidebar (whose row
                      // keeps Qt WebEngine's activeElement) are handed off by the
                      // hover-to-focus listener below instead.
                      const editorNode = editor.getDomNode();
                      const focusEditor = () => {
                        try {
                          const ae = document.activeElement;
                          const insideEditor = !!(editorNode && ae && editorNode.contains(ae));
                          const nowhere = !ae || ae === document.body || ae === document.documentElement;
                          if (insideEditor || nowhere) editor.focus();
                        } catch { /* editor torn down mid-switch */ }
                      };
                      focusEditor();
                      requestAnimationFrame(focusEditor);
                      [60, 140, 260].forEach((d) => setTimeout(focusEditor, d));

                      // Hover-to-focus: moving the pointer onto the canvas pulls the
                      // caret into this editor. Because it runs inside a genuine mouse
                      // gesture, Qt WebEngine honors it — the thing the programmatic
                      // focus-on-open (from the overlaid sidebar row) could not. This
                      // one listener covers every source (sidebar, chat panel, popups)
                      // since they all end with the pointer entering the canvas. Skips
                      // when focus is already in this editor or rests in an editable
                      // field elsewhere, so it never yanks the caret out of active typing.
                      const hoverFocus = () => {
                        try {
                          const ae = document.activeElement as HTMLElement | null;
                          if (editorNode && ae && editorNode.contains(ae)) return;
                          if (ae?.closest('.terminal-panel') || ae?.classList.contains('xterm-helper-textarea')) {
                            ae.blur();
                          } else if (ae && (ae.tagName === 'INPUT' || ae.tagName === 'TEXTAREA' || ae.isContentEditable)) {
                            const isHidden = ae.closest('.sidebar-panel:not(.sidebar-visible)') ||
                                             ae.closest('.chat-panel:not(.chat-visible)') ||
                                             (ae.offsetWidth === 0 && ae.offsetHeight === 0);
                            if (!isHidden) return;
                            ae.blur();
                          }
                          editor.focus();
                          const ta = editorNode?.querySelector('textarea.inputarea') as HTMLTextAreaElement | null;
                          if (ta) ta.focus({ preventScroll: true });
                        } catch { /* editor torn down mid-hover */ }
                      };
                      if (editorNode) editorNode.addEventListener('mouseenter', hoverFocus);

                      // Record a copy (path + line range + text) so the chat
                      // composer can turn a pasted selection into an "edit this"
                      // reference chip. Reads the selection straight from the
                      // model, so it doesn't depend on the clipboard write timing.
                      const captureCopy = () => {
                        try {
                          const sel = editor.getSelection();
                          const model = editor.getModel();
                          if (!sel || sel.isEmpty() || !model) return;
                          const text = model.getValueInRange(sel);
                          if (!text.trim()) return;
                          const p = pane.path || '';
                          setEditorCopy({
                            path: p,
                            name: p.split('/').pop() || 'untitled',
                            startLine: sel.startLineNumber,
                            endLine: sel.endLineNumber,
                            text,
                            at: Date.now(),
                          });
                        } catch { /* editor torn down mid-copy */ }
                      };
                      if (editorNode) editorNode.addEventListener('copy', captureCopy);

                      registerFindWidgetCrossFileNav(editor, monaco, pane.id);

                      // Persist view state on BOTH caret moves and pure scrolls
                      // (mouse wheel / scrollbar drag / keyboard page-down that
                      // doesn't move the caret), so switching tabs and back
                      // resumes the last scroll position regardless of where the
                      // caret sits or which element has focus. Debounced to
                      // coalesce bursts, but flushed synchronously on dispose so a
                      // quick scroll→switch still records the final offset.
                      let saveTimer: ReturnType<typeof setTimeout> | null = null;
                      const writeViewState = () => {
                        try {
                          const pos = editor.getPosition();
                          storeActions.setPaneViewState(pane.id, {
                            cursorPosition: pos
                              ? { lineNumber: pos.lineNumber, column: pos.column }
                              : pane.cursorPosition,
                            scrollTop: editor.getScrollTop(),
                          });
                        } catch { /* editor torn down mid-save */ }
                      };
                      const scheduleViewStateSave = () => {
                        if (saveTimer) clearTimeout(saveTimer);
                        saveTimer = setTimeout(() => { saveTimer = null; writeViewState(); }, 400);
                      };
                      try {
                        editor.onDidChangeCursorPosition(scheduleViewStateSave);
                        editor.onDidScrollChange(scheduleViewStateSave);
                      } catch { /* internal API drift */ }

                      try {
                        editor.onDidDispose(() => {
                          try { editorNode?.removeEventListener('mouseenter', hoverFocus); } catch { /* noop */ }
                          try { editorNode?.removeEventListener('copy', captureCopy); } catch { /* noop */ }
                          if (saveTimer) { clearTimeout(saveTimer); saveTimer = null; writeViewState(); }
                        });
                      } catch { /* noop */ }
                    }}
                    language={pane.language || 'plaintext'}
                    defaultValue={pane.content}
                    onChange={handleEditChange}
                    options={{
                      readOnly: !!pane.isReadOnly,
                      minimap: { enabled: true, side: 'right', showSlider: 'always', renderCharacters: false, maxColumn: 120 },
                      fontSize: store.editorFontSize || 13,
                      lineNumbers: 'on',
                      wordWrap: 'on',
                      automaticLayout: true,
                      padding: { top: 14, bottom: 14 },
                      scrollBeyondLastLine: false,
                      renderLineHighlight: 'all',
                      fontFamily: `'${store.editorFontFamily || 'FantasqueSansM Nerd Font Mono'}', 'JetBrainsMono Nerd Font Mono', monospace`,
                      cursorBlinking: 'smooth',
                      smoothScrolling: true,
                      accessibilitySupport: 'off',
                      experimentalGpuAcceleration: 'off',
                      inlineSuggest: { enabled: true },
                    }}
                  />
                )}
              </div>
            </div>
          );
        }

        if (pane.type === 'preview') {
          return <WebPreview key={pane.id} pane={pane} />;
        }

        if (pane.type === 'document') {
          return (
            <React.Suspense fallback={null}>
              <DocumentCanvas key={pane.id} pane={pane} />
            </React.Suspense>
          );
        }

        if (pane.type === 'spreadsheet') {
          return (
            <React.Suspense fallback={null}>
              <SpreadsheetCanvas key={pane.id} pane={pane} />
            </React.Suspense>
          );
        }

        if (pane.type === 'pdf') {
          return (
            <React.Suspense fallback={null}>
              <PdfCanvas key={pane.id} pane={pane} />
            </React.Suspense>
          );
        }

        if (pane.type === 'image-gallery') {
          return (
            <div key={pane.id} className="canvas-media-pane">
              <MediaGallery
                mediaItems={pane.data || (pane.path ? [{ name: pane.name, path: pane.path, type: 'file', size: 0 }] : [])}
                mediaType="image"
              />
            </div>
          );
        }

        if (pane.type === 'video-gallery') {
          return (
            <div key={pane.id} className="canvas-media-pane">
              <MediaGallery
                mediaItems={pane.data || (pane.path ? [{ name: pane.name, path: pane.path, type: 'file', size: 0 }] : [])}
                mediaType="video"
              />
            </div>
          );
        }

        if (pane.type === 'image' && pane.path) {
          return (
            <div key={pane.id} className="canvas-single-media">
              <img src={getMediaUrl(pane.path)} alt={pane.name} className="single-image-view" />
            </div>
          );
        }

        if (pane.type === 'video' && pane.path) {
          return (
            <div key={pane.id} className="canvas-single-media">
              <video src={getMediaUrl(pane.path)} controls autoPlay className="single-video-view" />
            </div>
          );
        }

        if (pane.type === 'audio' && pane.path) {
          return (
            <div key={pane.id} className="canvas-single-audio">
              <Music size={48} color="var(--accent-cyan)" />
              <div className="audio-title">{pane.name}</div>
              <audio src={getMediaUrl(pane.path)} controls autoPlay className="single-audio-player" />
            </div>
          );
        }

        return (
          <div key={pane.id} className="canvas-unsupported">
            <p>Unsupported view for {pane.name}</p>
          </div>
        );
      })}
    </div>
  );
};
