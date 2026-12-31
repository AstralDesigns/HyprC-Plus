/**
 * Agent App Global State & Store
 */
import { useState, useEffect, useRef } from 'react';
import { bridge } from './bridge';
import { EXTENSION_LANGUAGE_MAP } from './utils/monacoLanguages';
import { fetchGitStatus, GitFileStatus } from './utils/gitStatus';
import type { SelectionRef } from './utils/editorClipboard';
import { isBinaryOfficePath, encodeOfficeText, decodeOfficeText, arrayBufferToBase64 } from './components/office/officeTypes';
import type { SheetRenderMap, DocDeckTheme } from './components/office/officeInterop';

/** A print job request handed from a canvas to the global OfficePrintDialog. */
export interface PrintRequest {
  /** 'pdf' prints the on-disk file directly; the others materialize a print file from `master`. */
  kind: 'document' | 'spreadsheet' | 'pdf';
  path?: string;
  master?: string;
  title: string;
}

export interface DiffData {
  filePath: string;
  originalCode: string;
  modifiedCode: string;
  status: 'pending' | 'accepted' | 'rejected';
  additions?: number;
  deletions?: number;
  isNew?: boolean;
}

export interface PendingFileEdit {
  path: string;
  additions: number;
  deletions: number;
  isNew: boolean;
  oldContent: string;
  newContent: string;
  timestamp: number;
}

export interface CommandData {
  command: string;
  cwd?: string;
  status: 'pending' | 'approved' | 'running' | 'completed' | 'rejected';
  exitCode?: number;
  stdout?: string;
  stderr?: string;
}

export interface ToolCallData {
  id: string;
  name: string;
  arguments: any;
  result?: any;
  status: 'running' | 'completed' | 'error';
}

export interface PlanTask {
  id: string;
  title: string;
  status: 'pending' | 'in_progress' | 'completed' | 'blocked';
  detail?: string;
}

export interface PlanData {
  tasks: PlanTask[];
  updatedAt: number;
}

/**
 * A turn is stored as an ordered sequence of blocks, built in the order
 * events actually arrive — this is what lets a diff card or activity
 * timeline appear inline exactly where it happened, with normal response
 * text before and after it, instead of all text being concatenated into one
 * block rendered after every widget.
 */
export interface SuggestionOption {
  label: string;
  promptText: string;
  /** How the chip is dispatched when tapped: send as a fresh turn, or steer the running one. */
  sendAs?: 'send' | 'steer';
}

/** One choice inside a multi-question clarification. promptText defaults to label. */
export interface ClarifyOption {
  label: string;
  promptText?: string;
}

/** A single question in a Qoder-style clarification form. Its choices render as
 *  buttons plus a trailing free-text "Other" field (unless allowCustom is false). */
export interface ClarifyQuestion {
  question: string;
  options: ClarifyOption[];
  allowCustom?: boolean;
}

export interface SuggestionsData {
  mode: 'clarify' | 'next-step';
  question: string;
  options: SuggestionOption[];
  /** Optional multi-question form. When present it takes precedence over the
   *  single question/options row and pauses the turn until the user submits. */
  questions?: ClarifyQuestion[];
}

export type MessageBlock =
  | { type: 'text'; id: string; content: string }
  | { type: 'activity'; id: string; tools: ToolCallData[] }   // grouped ambient tool calls (read/list/search/plan)
  | { type: 'command'; id: string; tool: ToolCallData }        // elevated: exec_command / run_command
  | { type: 'diff'; id: string; diff: DiffData }              // elevated: write_file result
  | { type: 'reasoning'; id: string; content: string }         // real chain-of-thought (display-only)
  | { type: 'steer'; id: string; content: string }             // user instruction injected mid-run
  | { type: 'suggestions'; id: string; suggestions: SuggestionsData } // tappable clarify/next-step chips
  | { type: 'spec'; id: string; status: 'drafting' | 'ready'; markdown: string }   // spec-driven plan (§3.4)
  | { type: 'verification'; id: string; command: string; status: 'running' | 'complete'; exitCode?: number; output?: string; passed?: boolean }; // verification gate (§3.8)

export interface Message {
  id: string;
  role: 'user' | 'assistant' | 'system' | 'tool';
  content: string;
  timestamp: number;
  /** Client-generated id tagging an assistant turn's file edits so the whole
   *  turn can be rolled back at once ("Revert this turn", plan §3.7). */
  turnId?: string;
  blocks?: MessageBlock[];
  tools?: ToolCallData[];
  plan?: PlanData;
  diff?: DiffData;
  diffs?: DiffData[];
  command?: CommandData;
  attachments?: AttachmentData[];
  /** Editor selections pasted into the composer ("edit this" references),
   *  rendered as chips in the user bubble. Not sent verbatim to the model —
   *  the composer serialises them into a <selection> block in the prompt. */
  selectionRefs?: SelectionRef[];
}

export interface AttachmentData {
  path: string;
  name: string;
  kind: 'text' | 'image' | 'video' | 'file';
}

export interface Session {
  id: string;
  title: string;
  titleSource?: 'auto' | 'user';
  createdAt: number;
  updatedAt: number;
  messages: Message[];
}

export interface ModelInfo {
  id: string;
  name: string;
  size: string;
  vram: string;
  description: string;
  isDefault?: boolean;
  model?: string;
  model_lib?: string;
  required_features?: string[];
  toolSupport?: boolean;
}

export type FilePaneType = 'code' | 'markdown' | 'image' | 'video' | 'audio' | 'image-gallery' | 'video-gallery' | 'preview' | 'document' | 'spreadsheet' | 'pdf';

/** Which "new file" surface the format popup can produce. */
export type NewFileFormat = 'code' | 'document' | 'spreadsheet' | 'pdf';

export interface FilePane {
  id: string;
  name: string;
  path?: string;
  type: FilePaneType;
  content: string;
  sudoPassword?: string;
  isReadOnly?: boolean;
  isUnsaved?: boolean;
  savedContent?: string;
  language?: string;
  data?: any;
  cursorPosition?: { lineNumber: number; column: number };
  scrollTop?: number;
  /** mtime (ms) recorded at the last poll baseline; undefined until first probe. */
  diskMtime?: number;
  /** On-disk file changed while this tab held unsaved edits — surfaced as a badge. */
  externalChanged?: boolean;
  /** Markdown tabs: render a read-only preview instead of the Monaco editor. */
  mdPreview?: boolean;
  /** Office canvases: 'office' = WYSIWYG user view, 'source' = editable text master (Monaco) the agent diffs. */
  officeMode?: 'source' | 'office';
  /** Office canvases backed by a binary file on disk: true so Save re-encodes via officeInterop instead of writing text. */
  officeBinary?: boolean;
  /** Office canvases (doc + sheet): view zoom factor, persisted per-pane so it survives tab switches and reloads. */
  officeZoom?: number;
  /** Document canvas: ruler unit, persisted per-pane. */
  officeRulerUnit?: 'cm' | 'in';
  /** Spreadsheet canvas: index of the active sheet tab, persisted per-pane. */
  officeSheetActive?: number;
  /**
   * Spreadsheet canvas (binary .xlsx import only): display-only geometry captured
   * once at import — merged regions, custom column widths / row heights, and
   * cell-anchored images — keyed by sheet name. It never round-trips to the CSV
   * master or disk; it only drives how the grid is painted. See officeInterop.
   */
  officeSheetRender?: SheetRenderMap;
  /**
   * Document canvas (binary .docx import only): the file's own theme (representative
   * body/heading typefaces + default text colour) read once at import so an opened
   * report renders in its real fonts instead of a generic sans. Display-only; never
   * round-trips to disk. See officeInterop.
   */
  officeDocTheme?: DocDeckTheme;
}

export interface FileSystemItem {
  name: string;
  path: string;
  type: 'file' | 'folder';
  size?: number;
}

export interface Breadcrumb {
  name: string;
  path: string;
}

export const PRESET_MODELS: ModelInfo[] = [
  {
    id: 'Qwen2.5-Coder-1.5B-Instruct',
    name: 'Qwen2.5 Coder 1.5B Instruct',
    size: '~940 MB',
    vram: '~1.2 GB',
    description: 'Compact coding model with tool-use-friendly chat formatting.',
    toolSupport: true,
    isDefault: true,
  },
  {
    id: 'Qwen2.5-Coder-0.5B-Instruct',
    name: 'Qwen2.5 Coder 0.5B Instruct',
    size: '~379 MB',
    vram: '~600 MB',
    description: 'Fast lightweight coding model with tool-use-friendly chat formatting.',
    toolSupport: true,
  },
];


export interface AppState {
  sessions: Session[];
  activeSessionId: string;
  activeModel: string;
  modelStatus: 'idle' | 'downloading' | 'loading' | 'ready' | 'error';
  downloadProgress: { progress: number; text: string };
  projectPath: string;
  projectFiles: Array<{ name: string; isDir: boolean; size: number; path: string }>;
  selectedFile: string | null;
  selectedFileContent: string | null;
  agentRunning: boolean;
  /** Clarifying / next-step options the agent last offered for the running turn.
   *  Rendered as tappable chips above the composer; cleared when a new turn starts. */
  activeSuggestions: SuggestionsData | null;
  /** True while the agentic loop is blocked on the spec-driven Approve/Revise gate. */
  specApprovalPending: boolean;
  /** Composer "Spec-driven" toggle — drafts a plan and waits for approval before executing. */
  specMode: boolean;
  /** Open the durable-memories panel (agent markdown notes under the HyprCandy cache). */
  memoryPanelOpen: boolean;
  workspaceStartupEnabled: boolean;

  // Floating panel layout
  sidebarVisible: boolean;
  sidebarWidth: number;
  chatVisible: boolean;
  chatWidth: number;
  terminalVisible: boolean;
  terminalHeight: number;
  editorFocusToken: number;
  sidebarFocusToken: number;
  passwordPrompt: {
    open: boolean;
    filePath: string;
    targetType?: 'file' | 'directory';
    source?: 'sidebar' | 'canvas';
    error?: string;
    loading?: boolean;
  };
  modelManagerOpen: boolean;
  /** Which sub-tab the model manager popup shows. Transient UI state (not
   *  persisted); the chat gate flips this to 'agents' when opening the popup
   *  from the license prompt. */
  modelManagerTab: 'completions' | 'agents';
  profileOpen: boolean;
  githubToken: string;
  githubUser: {
    login: string;
    name: string;
    avatar_url: string;
    html_url: string;
    bio?: string;
    public_repos?: number;
  } | null;
  selectedRepo: string;

  // Mode in sidebar
  sidebarMode: 'files' | 'project';
  contextMode: 'minimal' | 'smart' | 'full';

  // Filesystem navigation state
  currentPath: string;
  directoryContent: FileSystemItem[];
  navigationHistory: string[];
  historyIndex: number;
  showDotfiles: boolean;
  showProjectDotfiles: boolean;
  dialogShowHidden: boolean | null;

  // Canvas Panes
  panes: FilePane[];
  activePaneId: string | null;

  // Legacy mappings for backwards compatibility
  openFiles: string[];
  activeOpenFile: string | null;
  openFileContents: Record<string, string>;
  customModels: ModelInfo[];

  // Context files and images for chat
  contextFiles: Array<{ path: string; name: string }>;
  contextImages: Array<{ path: string; data: string }>;

  // Pending write_file edits awaiting accept/reject, keyed by absolute path.
  // Mirrors the Python runtime's PENDING_EDITS registry (see /api/files/pending).
  pendingFiles: Record<string, PendingFileEdit>;

  // Git working-tree status per absolute path (from `git status --porcelain`).
  gitStatus: Record<string, GitFileStatus>;
  // Absolute paths whose open editor currently reports >=1 error marker.
  errorFiles: Record<string, true>;

  // Filesystem event feed (inotify): a revision bumped on each drain batch, and
  // the directories touched in the latest batch (keyed for O(1) membership).
  fsRev: number;
  fsDirtyDirs: Record<string, true>;

  // Monaco editor theme
  monacoTheme: string;

  // ── Hybrid inference ─────────────────────────────────────────────────────
  /** 'byok' = user's own API key (OpenRouter/Groq), 'cloud' = Vercel AI Gateway (Pro).
   *  The old 'local' (WebLLM/llama.cpp) mode is fully removed — persisted states
   *  with 'local' migrate to 'byok' in loadPersistedState(). */
  inferenceMode: 'byok' | 'cloud';
  /** Validated Lemon Squeezy license key — stored via GJS libsecret on save */
  licenseKey: string;
  /** Selected cloud model id (e.g. 'google/gemini-2.5-flash') */
  cloudModel: string;
  /** Remaining token allowance shown in Cloud tab */
  cloudCredits: number;
  /** True once the local Python runtime server at :17900 responds to /health */
  runtimeServerReady: boolean;

  // ── BYOK (Bring Your Own Key) ─────────────────────────────────────────────
  /** Active BYOK provider: 'google' | 'openai' | 'anthropic' | 'xai' | null */
  byokProvider: string | null;
  /** Per-provider API keys saved in browser (synced to Python runtime on use) */
  byokKeys: Record<string, string>;
  /** Selected model id for the active BYOK provider */
  byokModel: string;
  /** Lemon Squeezy license key for BYOK subscription ($5/mo) — validated against LS License API directly */
  byokLicenseKey: string;
  /** Lemon Squeezy instance_id returned on first activation — stored for periodic re-validation */
  byokLicenseInstanceId: string;
  /** Unix ms of the last time the Gumroad subscription verified `active`. Drives the
      24h grace window: an inactive key keeps the UI unlocked until this goes stale. */
  licenseLastActiveAt: number;
  /** Unix ms when the built-in 14-day (2-week) free trial began. */
  trialStartedAt: number;
  /** Selected Nerd Mono font family for the workspace & Monaco editor. */
  editorFontFamily: string;
  /** Editor & UI monospace font size (px). */
  editorFontSize: number;

  // ── Inline completions (Monaco ghost text) ────────────────────────────────
  /** Provider backing inline completions: 'cerebras' | 'openrouter' | 'groq' | null */
  completionsProvider: string | null;
  /** Selected completion model id for the completionsProvider */
  completionsModel: string;
  /** Opt-in master switch for Monaco inline ghost-text completions. Default
   *  false so nothing fires provider requests until the user enables it. */
  inlineCompletionsEnabled: boolean;
  /** Opt-in "next-edit jump" hints: after an idle pause the model names the
   *  line most likely needing the next edit and we surface a Tab-to-jump hint.
   *  Rides the same completions provider/key, so it stays inert until both this
   *  and inlineCompletionsEnabled are on. Default false. */
  jumpSuggestionsEnabled: boolean;

  // ── AI Engine Settings & Categorization ───────────────────────────────────
  activeBackendCategory: 'local' | 'cloud';
  ollamaModel: string;
  ollamaCompletionsModel: string;
  ollamaAutoStart: boolean;
  ollamaStatus: {
    online: boolean;
    version?: string;
    host?: string;
    error?: string;
  } | null;
  /** In-flight / just-finished Ollama weight pulls, keyed by model tag. Held in
   *  the global store (NOT component state) so a pull keeps tracking across a
   *  ModelManager hide/show: the user can close the popup, keep working, and
   *  re-open to the current percentage — or the installed state once done. The
   *  backend task runs independently, so this is purely the UI's live mirror.
   *  Transient: never persisted (task ids die with the runtime process). */
  ollamaPulls: Record<string, { taskId: string; percent: number; status: string; error?: string; done: boolean }>;
  aiSettings: {
    openrouter: {
      temperature: number;
      reasoningEffort: 'low' | 'medium' | 'high';
      reasoningTokens: number; // -1 for uncapped / max
      maxOutputTokens: number; // -1 for uncapped / max
      topP: number;
    };
    ollama: {
      host: string;
      temperature: number;
      numCtx: number;
      maxOutputTokens: number;
      topP: number;
    };
  };
}

const STORAGE_KEY = 'hyprcandy_agent_state_v2';

function getHomeDir(): string {
  // The real user's HOME is only known at runtime: the host delivers it via
  // the 'runtime_config' bridge message (bridge.ts sets __hyprcandyHome).
  // Before that arrives (fresh install) we return a neutral '' placeholder —
  // never a hardcoded path, which used to leak the original developer's own
  // home directory into new users' file browser. bridge.ts
  // corrects currentPath/navigationHistory once the real home is known.
  if (typeof window !== 'undefined') {
    const w = window as any;
    return w.__hyprcandyHome || w.__USER_HOME__ || '';
  }
  return '';
}

function createDefaultSession(): Session {
  const now = Date.now();
  return {
    id: 'session_' + now,
    title: 'New Conversation',
    createdAt: now,
    updatedAt: now,
    messages: []
  };
}

function getLanguageForExt(ext: string): string {
  return EXTENSION_LANGUAGE_MAP[ext.toLowerCase()] || 'plaintext';
}

function loadInitialState(): AppState {
  const defSession = createDefaultSession();
  const home = getHomeDir();
  const defaultState: AppState = {
    sessions: [defSession],
    activeSessionId: defSession.id,
    // No model is active until the user picks a provider/backend. Seeding a
    // model here makes the header chip and the Model Manager report an agent as
    // configured on a brand-new install (see the BYOK defaults below).
    activeModel: '',
    modelStatus: 'ready',
    downloadProgress: { progress: 0, text: '' },
    // Projects stay empty until the user picks a folder in the Project tab
    // (Sidebar.tsx). Nothing auto-seeds this — the host's HOME only drives the
    // Files tab (currentPath below), never a project root.
    projectPath: '',
    projectFiles: [],
    selectedFile: null,
    selectedFileContent: null,
    agentRunning: false,
    activeSuggestions: null,
    specApprovalPending: false,
    specMode: false,
    memoryPanelOpen: false,
    workspaceStartupEnabled: true,
    
    // Floating panels default: hidden on a very first launch, so a new workspace
    // opens on the editor alone. They are pure overlays (theme.css keeps them
    // display:none until *-visible is applied) and are reachable from the Header
    // icon buttons, CTRL+1 / CTRL+2 and the click-away backdrop; once the user has
    // toggled one, their choice persists through the blob below.
    sidebarVisible: false,
    sidebarWidth: 260,
    chatVisible: false,
    chatWidth: 380,
    terminalVisible: false,
    terminalHeight: 240,
    editorFocusToken: 0,
    sidebarFocusToken: 0,
    passwordPrompt: {
      open: false,
      filePath: '',
      targetType: undefined,
      source: undefined,
      error: undefined,
      loading: false,
    },
    modelManagerOpen: false,
    modelManagerTab: 'completions' as const,
    profileOpen: false,
    githubToken: '',
    githubUser: null,
    selectedRepo: '',
    sidebarMode: 'files',
    contextMode: 'minimal',

    currentPath: home,
    directoryContent: [],
    navigationHistory: [home],
    historyIndex: 0,
    showDotfiles: false,
    showProjectDotfiles: false,
    dialogShowHidden: null,

    panes: [],
    activePaneId: null,

    openFiles: [],
    activeOpenFile: null,
    openFileContents: {},
    customModels: [],

    contextFiles: [],
    contextImages: [],
    pendingFiles: {},
    gitStatus: {},
    errorFiles: {},
    fsRev: 0,
    fsDirtyDirs: {},

    monacoTheme: 'matugen',

    // Hybrid inference defaults
    inferenceMode: 'byok' as const,
    licenseKey: '',
    cloudModel: 'google/gemini-2.5-flash',
    cloudCredits: 0,
    runtimeServerReady: true,

    // BYOK defaults. No provider is active on a fresh install: the app's own
    // invariant is that `byokProvider` is non-null only once that provider has
    // an API key (or is the local Ollama backend), and `handleRevokeProvider`
    // / the license-revoke button already write `null` + `''`, so "nothing
    // selected yet" is a fully supported, fully rendered state -- the header
    // chip reads "Select an agent" and each provider shows "API key required to
    // activate". Pre-seeding 'openrouter' here broke that: the Agents tab lit
    // OpenRouter up as the Active Provider with openrouter/free pinned, and
    // because its pill toggle is disabled while no key exists, it read as
    // locked on with no way back off.
    byokProvider: null,
    byokKeys: {},
    byokModel: '',
    byokLicenseKey: '',
    byokLicenseInstanceId: '',
    licenseLastActiveAt: 0,
    trialStartedAt: Date.now(),
    editorFontFamily: 'FantasqueSansM Nerd Font Mono',
    editorFontSize: 13,

    // Inline completions defaults (opt-in). Off by default: a key-less provider
    // cannot serve ghost text, so pre-selecting one only made the Completions
    // tab look active-and-locked. OpenRouter remains the suggested provider in
    // the UI and the provider's own `defaultModel` still applies the moment a
    // key is actually saved.
    completionsProvider: null,
    completionsModel: '',
    inlineCompletionsEnabled: false,
    jumpSuggestionsEnabled: false,

    // Local / Cloud categorization and AI parameters
    activeBackendCategory: 'cloud',
    ollamaModel: 'qwen2.5-coder:7b',
    ollamaCompletionsModel: 'qwen2.5-coder:7b',
    ollamaAutoStart: false,
    ollamaStatus: null,
    ollamaPulls: {},
    aiSettings: {
      openrouter: {
        temperature: 0.2,
        reasoningEffort: 'high',
        reasoningTokens: 16384,
        maxOutputTokens: 16384,
        topP: 1.0,
      },
      ollama: {
        host: 'http://127.0.0.1:11434',
        temperature: 0.2,
        numCtx: 32768,
        maxOutputTokens: 8192,
        topP: 0.9,
      },
    },
  };

  const persisted = readPersistedBlob();
  if (persisted) return sanitizePersisted(defaultState, defSession, persisted);

  return defaultState;
}

// The exact subset of state the durable mirror (localStorage + the bridge's
// store_persist file) carries. Shared by both persist sinks so the on-disk
// JSON stays byte-compatible with the historical localStorage payload.
function persistedSnapshot() {
  const next = currentState;
  return {
    sessions: next.sessions,
    activeSessionId: next.activeSessionId,
    activeModel: next.activeModel,
    projectPath: next.projectPath,
    projectFiles: next.projectFiles,
    sidebarVisible: next.sidebarVisible,
    sidebarWidth: next.sidebarWidth,
    chatVisible: next.chatVisible,
    chatWidth: next.chatWidth,
    terminalVisible: next.terminalVisible,
    terminalHeight: next.terminalHeight,
    sidebarMode: next.sidebarMode,
    contextMode: next.contextMode,
    customModels: next.customModels,
    contextFiles: next.contextFiles,
    contextImages: next.contextImages,
    currentPath: next.currentPath,
    panes: next.panes.map(p => ({ ...p, isUnsaved: false })),
    activePaneId: next.activePaneId,
    workspaceStartupEnabled: next.workspaceStartupEnabled,
    // Which backend was active — restored on next launch so the header
    // chip and Model Manager view reflect it instead of resetting to the
    // default. Provider API keys (byokKeys) stay out of the blob and are
    // synced through secret-tool/libsecret; the Gumroad license key persists
    // here like githubToken so Agents stay unlocked across a webview reload.
    inferenceMode: next.inferenceMode,
    byokProvider: next.byokProvider,
    byokModel: next.byokModel,
    cloudModel: next.cloudModel,
    completionsProvider: next.completionsProvider,
    completionsModel: next.completionsModel,
    inlineCompletionsEnabled: next.inlineCompletionsEnabled,
    jumpSuggestionsEnabled: next.jumpSuggestionsEnabled,
    byokLicenseKey: next.byokLicenseKey,
    byokLicenseInstanceId: next.byokLicenseInstanceId,
    licenseLastActiveAt: next.licenseLastActiveAt,
    trialStartedAt: next.trialStartedAt,
    editorFontFamily: next.editorFontFamily,
    editorFontSize: next.editorFontSize,
    specMode: next.specMode,
    githubToken: next.githubToken,
    githubUser: next.githubUser,
    selectedRepo: next.selectedRepo,
    activeBackendCategory: next.activeBackendCategory,
    ollamaModel: next.ollamaModel,
    ollamaCompletionsModel: next.ollamaCompletionsModel,
    ollamaAutoStart: next.ollamaAutoStart,
    aiSettings: next.aiSettings,
  };
}

function readPersistedBlob(): any | null {
  try {
    // 1. Authoritative durable mirror pre-injected into HTML by agent_loopback_server
    const pending = typeof window !== 'undefined' ? (window as any).__hyprcandyPendingStoreState : null;
    if (pending && Array.isArray(pending.sessions) && pending.sessions.length > 0) {
      return pending;
    }
    // 2. Fallback to localStorage
    const saved = localStorage.getItem(STORAGE_KEY) || localStorage.getItem('hyprcandy_agent_state_v1');
    if (!saved) return null;
    const parsed = JSON.parse(saved);
    if (parsed && Array.isArray(parsed.sessions) && parsed.sessions.length > 0) return parsed;
  } catch (e) {
    console.warn('Failed to parse persisted state:', e);
  }
  return null;
}

function sanitizePersisted(defaultState: AppState, defSession: Session, parsed: any): AppState {
  return {
    ...defaultState,
    ...parsed,
    sessions: Array.isArray(parsed.sessions)
      ? parsed.sessions.map((s: Session) => ({
          ...s,
          messages: Array.isArray(s.messages)
            ? s.messages.filter((m: any) => m.id !== 'msg_welcome')
            : []
        }))
      : [defSession],
    monacoTheme: 'matugen',
    projectFiles: Array.isArray(parsed.projectFiles) ? parsed.projectFiles : [],
    activeModel: (() => {
      if (parsed.inferenceMode === 'cloud') {
        return (typeof parsed.cloudModel === 'string' && parsed.cloudModel)
          ? parsed.cloudModel
          : (typeof parsed.activeModel === 'string' ? parsed.activeModel : 'google/gemini-2.5-flash');
      }
      if (parsed.inferenceMode === 'byok') {
        // No BYOK model means no agent is configured -- carry the emptiness
        // through instead of conjuring a default, or the restored blob would
        // claim an active model the user never picked.
        return (typeof parsed.byokModel === 'string' && parsed.byokModel)
          ? parsed.byokModel
          : (typeof parsed.activeModel === 'string' ? parsed.activeModel : '');
      }
      return (typeof parsed.byokModel === 'string' && parsed.byokModel) || '';
    })(),
    modelStatus: 'ready',
    downloadProgress: { progress: 0, text: '' },
    agentRunning: false,
    selectedFile: null,
    selectedFileContent: null,
    workspaceStartupEnabled: typeof parsed.workspaceStartupEnabled === 'boolean' ? parsed.workspaceStartupEnabled : true,
    panes: dedupePanesById(Array.isArray(parsed.panes) ? parsed.panes : []),
    activePaneId: parsed.activePaneId || null,
    // Absent key = first-ever launch (defaults decide); a persisted boolean is the
    // user's own choice and always wins. Both panels ship hidden.
    sidebarVisible: typeof parsed.sidebarVisible === 'boolean' ? parsed.sidebarVisible : defaultState.sidebarVisible,
    chatVisible: typeof parsed.chatVisible === 'boolean' ? parsed.chatVisible : defaultState.chatVisible,
    terminalVisible: typeof parsed.terminalVisible === 'boolean' ? parsed.terminalVisible : defaultState.terminalVisible,
    editorFocusToken: 0,
    sidebarFocusToken: 0,
    passwordPrompt: {
      open: false,
      filePath: '',
      targetType: undefined,
      source: undefined,
      error: undefined,
      loading: false,
    },
    contextMode: 'minimal',
    sidebarWidth: typeof parsed.sidebarWidth === 'number' ? parsed.sidebarWidth : 260,
    chatWidth: typeof parsed.chatWidth === 'number' ? parsed.chatWidth : 380,
    terminalHeight: typeof parsed.terminalHeight === 'number' ? parsed.terminalHeight : 240,
    customModels: Array.isArray(parsed.customModels)
      ? parsed.customModels.filter((model: ModelInfo) => model?.id)
      : [],
    inferenceMode: parsed.inferenceMode === 'cloud' ? 'cloud' : 'byok',
    // Same rule the completions backend got below: honour what was persisted,
    // including an explicit "nothing selected". A BYOK provider is only ever
    // meaningful alongside its key (which never enters this blob), and revoke /
    // license-revoke deliberately persist null + '' -- coercing them back to
    // openrouter re-activated a provider the user had just switched off, which
    // is what made OpenRouter look permanently locked on.
    byokProvider: typeof parsed.byokProvider === 'string' && parsed.byokProvider ? parsed.byokProvider : null,
    byokModel: typeof parsed.byokModel === 'string' ? parsed.byokModel : '',
    cloudModel: typeof parsed.cloudModel === 'string' ? parsed.cloudModel : defaultState.cloudModel,
    // Respect the user's persisted completions backend. An absent or explicit
    // null stays "off" (defaultState.completionsProvider). Previously this
    // coerced any non-openrouter value — including an explicit null "off" or a
    // local 'ollama' choice — back to 'openrouter', which (a) re-enabled
    // OpenRouter completions on every new session and (b) left the OpenRouter
    // provider wearing the preserved Ollama model id (completionsModel is kept
    // verbatim below), so it also looked "active" with the wrong model even
    // though the user's last choice was something else.
    completionsProvider: typeof parsed.completionsProvider === 'string'
      ? (['openrouter', 'ollama', 'cerebras', 'groq'].includes(parsed.completionsProvider) ? parsed.completionsProvider : null)
      : (parsed.completionsProvider === null ? null : defaultState.completionsProvider),
    completionsModel: typeof parsed.completionsModel === 'string' ? parsed.completionsModel : '',
    inlineCompletionsEnabled: typeof parsed.inlineCompletionsEnabled === 'boolean' ? parsed.inlineCompletionsEnabled : false,
    jumpSuggestionsEnabled: typeof parsed.jumpSuggestionsEnabled === 'boolean' ? parsed.jumpSuggestionsEnabled : false,
    activeBackendCategory: 'cloud',
    ollamaModel: typeof parsed.ollamaModel === 'string' && parsed.ollamaModel ? parsed.ollamaModel : 'qwen2.5-coder:7b',
    ollamaCompletionsModel: typeof parsed.ollamaCompletionsModel === 'string' && parsed.ollamaCompletionsModel ? parsed.ollamaCompletionsModel : 'qwen2.5-coder:7b',
    ollamaAutoStart: false,
    ollamaStatus: null,
    // Pulls are transient and tied to live runtime task ids; a fresh session (or
    // a runtime restart) always starts with none in flight.
    ollamaPulls: {},
    aiSettings: {
      openrouter: {
        temperature: typeof parsed.aiSettings?.openrouter?.temperature === 'number' ? parsed.aiSettings.openrouter.temperature : 0.2,
        reasoningEffort: ['low', 'medium', 'high'].includes(parsed.aiSettings?.openrouter?.reasoningEffort) ? parsed.aiSettings.openrouter.reasoningEffort : 'high',
        reasoningTokens: typeof parsed.aiSettings?.openrouter?.reasoningTokens === 'number' ? parsed.aiSettings.openrouter.reasoningTokens : 16384,
        maxOutputTokens: typeof parsed.aiSettings?.openrouter?.maxOutputTokens === 'number' ? parsed.aiSettings.openrouter.maxOutputTokens : 16384,
        topP: typeof parsed.aiSettings?.openrouter?.topP === 'number' ? parsed.aiSettings.openrouter.topP : 1.0,
      },
      ollama: {
        host: typeof parsed.aiSettings?.ollama?.host === 'string' && !parsed.aiSettings.ollama.host.includes('localhost')
          ? parsed.aiSettings.ollama.host
          : 'http://127.0.0.1:11434',
        temperature: typeof parsed.aiSettings?.ollama?.temperature === 'number' ? parsed.aiSettings.ollama.temperature : 0.2,
        numCtx: typeof parsed.aiSettings?.ollama?.numCtx === 'number' ? parsed.aiSettings.ollama.numCtx : 32768,
        maxOutputTokens: typeof parsed.aiSettings?.ollama?.maxOutputTokens === 'number' ? parsed.aiSettings.ollama.maxOutputTokens : 8192,
        topP: typeof parsed.aiSettings?.ollama?.topP === 'number' ? parsed.aiSettings.ollama.topP : 0.9,
      },
    },
    byokLicenseKey: typeof parsed.byokLicenseKey === 'string' ? parsed.byokLicenseKey : '',
    byokLicenseInstanceId: typeof parsed.byokLicenseInstanceId === 'string' ? parsed.byokLicenseInstanceId : '',
    licenseLastActiveAt: typeof parsed.licenseLastActiveAt === 'number' ? parsed.licenseLastActiveAt : 0,
    trialStartedAt: (typeof parsed.trialStartedAt === 'number' && parsed.trialStartedAt > 0) ? parsed.trialStartedAt : Date.now(),
    editorFontFamily: (typeof parsed.editorFontFamily === 'string' && parsed.editorFontFamily.trim()) ? parsed.editorFontFamily : 'FantasqueSansM Nerd Font Mono',
    editorFontSize: (typeof parsed.editorFontSize === 'number' && parsed.editorFontSize >= 10 && parsed.editorFontSize <= 22) ? parsed.editorFontSize : 13,
    currentPath: (parsed.currentPath && parsed.currentPath !== '/var/tmp' && !parsed.currentPath.startsWith('/var/tmp/'))
      ? parsed.currentPath
      : defaultState.currentPath,
  };
}

export const TRIAL_DURATION_MS = 14 * 24 * 60 * 60 * 1000;

export function getTrialRemainingMs(st: Pick<AppState, 'trialStartedAt'>): number {
  const started = st.trialStartedAt || Date.now();
  return Math.max(0, TRIAL_DURATION_MS - (Date.now() - started));
}

export function hasAgentsAccess(st: Pick<AppState, 'byokLicenseKey' | 'trialStartedAt'>): boolean {
  return Boolean(st.byokLicenseKey) || getTrialRemainingMs(st) > 0;
}

let currentState: AppState = loadInitialState();
const listeners = new Set<(state: AppState) => void>();

// True once anything changed the store locally. The bridge's durable
// store_state (mirrored from agent-state.json) is authoritative at boot, but
// if the session already diverged (e.g. runtime_config set projectPath) a
// late arrival must not clobber that — it merges only over an untouched store.
let localMutated = false;

let storeDirty = false;
let storePersistScheduled = false;
let storePersistTimer: ReturnType<typeof setTimeout> | null = null;
const STORE_PERSIST_DEBOUNCE_MS = 250;

function persistStore() {
  storePersistScheduled = false;
  if (!storeDirty) return;
  storeDirty = false;
  const blob = JSON.stringify(persistedSnapshot());
  try {
    localStorage.setItem(STORAGE_KEY, blob);
  } catch (e) {
    console.warn('Failed to save to localStorage:', e);
  }
  // Durable mirror: the quickshell loopback server writes this blob to
  // ~/.local/share/hyprcandy/agent-state.json immediately, so a hard kill
  // (which never flushes Chromium leveldb) can no longer reset the store.
  bridge.storePersist(blob).catch(() => {});
}

function schedulePersist() {
  storeDirty = true;
  if (storePersistScheduled) return;
  storePersistScheduled = true;
  storePersistTimer = setTimeout(() => {
    storePersistTimer = null;
    persistStore();
  }, STORE_PERSIST_DEBOUNCE_MS);
}

export function persistStoreNow() {
  if (storePersistTimer !== null) {
    clearTimeout(storePersistTimer);
    storePersistTimer = null;
  }
  persistStore();
}

export function getStore(): AppState {
  return currentState;
}

// ── Bridge-backed durable hydration ────────────────────────────────────
// The loopback shim dispatches {type:'store_state'} from the bootstrap reply
// (bridge.ts re-emits it as the agent_store_state event). localStorage may be
// empty on a fresh session (Chromium flush timing); the server file is not.
function hydrateFromDurable(parsed: any) {
  try {
    if (!parsed || !Array.isArray(parsed.sessions) || parsed.sessions.length === 0) return;
    if (localMutated) return;
    const defSession = createDefaultSession();
    currentState = sanitizePersisted({ ...currentState, sessions: [defSession], activeSessionId: defSession.id }, defSession, parsed);
    listeners.forEach(fn => { fn(currentState); });
  } catch (e) {
    console.warn('Failed to hydrate from bridge store_state:', e);
  }
}

if (typeof window !== 'undefined') {
  window.addEventListener('agent_store_state', (e: any) => {
    if (e.detail) hydrateFromDurable(e.detail);
  });
  const pending = (window as any).__hyprcandyPendingStoreState;
  if (pending) {
    (window as any).__hyprcandyPendingStoreState = null;
    hydrateFromDurable(pending);
  }
}

export function setStore(updater: Partial<AppState> | ((prev: AppState) => Partial<AppState>)) {
  const partial = typeof updater === 'function' ? updater(currentState) : updater;
  const next: AppState = { ...currentState, ...partial };
  // Global invariant: panes always hold unique ids (see dedupePanesById). This
  // neutralises any append that would otherwise create a duplicate-id pane, which
  // is what stacks identical office canvases and drives the reported flicker.
  if (partial.panes && Array.isArray(next.panes)) next.panes = dedupePanesById(next.panes);
  currentState = next;

  localMutated = true;
  schedulePersist();

  try {
    listeners.forEach(fn => fn(currentState));
  } catch (listenerErr) {
    console.error('Listener threw in setStore:', listenerErr);
  }
}

export function useStore(): [AppState, typeof setStore] {
  const [state, setState] = useState<AppState>(currentState);

  useEffect(() => {
    listeners.add(setState);
    return () => {
      listeners.delete(setState);
    };
  }, []);

  return [state, setStore];
}

function shallowEqual(a: any, b: any): boolean {
  if (Object.is(a, b)) return true;
  if (typeof a !== 'object' || a === null || typeof b !== 'object' || b === null) return false;
  const keysA = Object.keys(a);
  const keysB = Object.keys(b);
  if (keysA.length !== keysB.length) return false;
  for (const key of keysA) {
    if (!Object.is(a[key], b[key])) return false;
  }
  return true;
}

/**
 * Selective subscription: only re-renders when the selected slice actually
 * changes (per isEqual, shallow by default) — unlike useStore(), which
 * re-renders on every single setStore() call anywhere in the app. Use this
 * for components that don't need to react to the high-frequency updates
 * (e.g. chat streaming touches `sessions` roughly every 80ms) but do read
 * from the store — Canvas/Monaco being the main example, since re-rendering
 * an editor that often produces visible flicker with no functional benefit.
 */
export function useStoreSelector<T>(selector: (s: AppState) => T, isEqual: (a: T, b: T) => boolean = shallowEqual): T {
  const selectorRef = useRef(selector);
  selectorRef.current = selector;
  const isEqualRef = useRef(isEqual);
  isEqualRef.current = isEqual;

  const [selected, setSelected] = useState<T>(() => selector(currentState));
  const selectedRef = useRef(selected);
  selectedRef.current = selected;

  useEffect(() => {
    const check = () => {
      const next = selectorRef.current(currentState);
      if (!isEqualRef.current(selectedRef.current, next)) {
        selectedRef.current = next;
        setSelected(next);
      }
    };
    check(); // catch any change that happened between initial render and this effect mounting
    listeners.add(check);
    return () => { listeners.delete(check); };
  }, []);

  return selected;
}

let untitledCount = 1;

// Collapse a pane list to unique ids (keep first occurrence). Duplicate-id panes
// are the root cause of the office-canvas stacking bug: every entry whose id
// equals activePaneId passes the active-only render filter, so N same-id panes
// mount N full DocumentCanvas DOM trees (rulers / pages "duplicating", elements
// "carrying over", and constant flicker). Applied centrally in setStore and on
// load so the store can never hold two panes with the same id.
function dedupePanesById(panes: FilePane[]): FilePane[] {
  const seen = new Set<string>();
  const out: FilePane[] = [];
  for (const p of panes) {
    if (seen.has(p.id)) continue;
    seen.add(p.id);
    out.push(p);
  }
  return out.length === panes.length ? panes : out;
}

// Allocate an "untitled-<n>.<ext>" id guaranteed not to exist, advancing the
// shared counter. Used by every new-file path so ids stay unique even across a
// reload with restored untitled panes.
function allocUntitledId(panes: FilePane[], ext: string): string {
  let n = untitledCount;
  let id = `untitled-${n}.${ext}`;
  while (panes.some(p => p.id === id)) { n++; id = `untitled-${n}.${ext}`; }
  untitledCount = n + 1;
  return id;
}

// Map an office pane type to its interop kind (null for non-office panes).
function officeKindOf(type: FilePaneType): 'document' | 'spreadsheet' | null {
  return type === 'document' ? 'document' : type === 'spreadsheet' ? 'spreadsheet' : null;
}

// Resolve a file path's display name + Monaco pane type/language purely from its
// extension (no disk reads). Shared by openFileByPath and saveFileAs so a saved
// or opened file lands on the right editor mode / tab label.
function metaFromPath(path: string): { name: string; ext: string; type: FilePaneType; language: string } {
  const name = path.split('/').pop() || path;
  const ext = name.split('.').pop()?.toLowerCase() || '';
  // Document files persist as universal Word-HTML `.doc`; `.docx`/`.dotx` are
  // imported (read-only binary). Spreadsheet OOXML is binary too.
  if (['doc', 'docx', 'dotx', 'docm'].includes(ext)) return { name, ext, type: 'document', language: 'html' };
  if (['xlsx', 'xls', 'xlsm', 'ods'].includes(ext)) return { name, ext, type: 'spreadsheet', language: 'plaintext' };
  if (ext === 'md') return { name, ext, type: 'markdown', language: 'markdown' };
  if (ext === 'csv' || ext === 'tsv') return { name, ext, type: 'spreadsheet', language: 'plaintext' };
  if (ext === 'pdf') return { name, ext, type: 'pdf', language: 'plaintext' };
  if (['png', 'jpg', 'jpeg', 'webp', 'svg', 'gif'].includes(ext)) return { name, ext, type: 'image-gallery', language: 'plaintext' };
  if (['mp4', 'webm', 'mov', 'mkv'].includes(ext)) return { name, ext, type: 'video-gallery', language: 'plaintext' };
  if (['mp3', 'wav', 'ogg', 'flac'].includes(ext)) return { name, ext, type: 'audio', language: 'plaintext' };
  return { name, ext, type: 'code', language: getLanguageForExt(ext) };
}

// Media extensions each gallery surface lists, keyed by gallery pane type.
const GALLERY_EXTS: Record<'image-gallery' | 'video-gallery', string[]> = {
  'image-gallery': ['png', 'jpg', 'jpeg', 'webp', 'svg', 'gif'],
  'video-gallery': ['mp4', 'webm', 'mov', 'mkv'],
};

// Turn a folder listing into gallery tiles (the shape a gallery pane opens with),
// so the open-time scan and the post-mutation refresh can never drift apart.
function buildGalleryItems(
  dirPath: string,
  type: 'image-gallery' | 'video-gallery',
  items: Array<{ name: string; isDir: boolean; size: number }>,
): Array<{ name: string; path: string; type: 'file'; size: number }> {
  const set = GALLERY_EXTS[type];
  const base = dirPath.replace(/\/+$/, '');
  return items
    .filter(i => !i.isDir && set.includes(i.name.split('.').pop()?.toLowerCase() || ''))
    .map(i => ({ name: i.name, path: `${base}/${i.name}`, type: 'file' as const, size: i.size }));
}

// Tab label for a media gallery: the containing folder, since the surface lists
// that folder rather than whichever picture was clicked to open it.
function galleryFolderLabel(filePath: string): string {
  const dir = filePath.slice(0, filePath.lastIndexOf('/'));
  const leaf = dir.slice(dir.lastIndexOf('/') + 1);
  return leaf || '/';
}

// Immediate parent directory of a file path ('/' for a top-level file).
function parentDirOfPath(filePath: string): string {
  return filePath.slice(0, filePath.lastIndexOf('/')) || '/';
}

// Tab label after a path change: media galleries keep naming their folder (the
// surface IS the folder, not whichever file opened it), everything else takes the
// leaf file name.
function paneLabelAfterMove(pane: FilePane, path: string): string {
  return pane.type === 'image-gallery' || pane.type === 'video-gallery'
    ? galleryFolderLabel(path)
    : (path.split('/').pop() || path);
}

// Determine whether a file requires superuser / password authentication to open.
// Standard exclusions: mounted drives, external devices (/media/, /run/media/, /mnt/)
// and temporary paths (/tmp/, /dev/shm/, /run/user/), unless permission fails.
export function isPathProtected(filePath: string): boolean {
  if (!filePath) return false;
  const home = (typeof window !== 'undefined' && ((window as any).__hyprcandyHome || (window as any).__USER_HOME__)) || '/home';
  if (filePath.startsWith(home) || filePath.startsWith('/home/')) {
    return false;
  }
  const exclusions = [
    '/media/',
    '/run/media/',
    '/mnt/',
    '/tmp/',
    '/dev/shm/',
    '/run/user/',
  ];
  for (const excl of exclusions) {
    if (filePath.startsWith(excl)) {
      return false;
    }
  }
  return true;
}

let lastToggleSidebarTime = 0;
let lastToggleChatTime = 0;
let lastToggleTerminalTime = 0;

/* Store Actions */
// Suppression window for local saves so inotify / statPoll echo does not flag externalChanged
const localWriteSuppressions = new Map<string, number>();
/** Paths with a writeFile in flight. saveFile clears isUnsaved optimistically
 * before the write lands; without this guard a queued external fs event (or
 * stat poll) could reload the PRE-write disk bytes over the user's buffer. */
const localSaveInFlight = new Set<string>();

export const storeActions = {
  focusEditor: () => {
    setStore(prev => ({ editorFocusToken: prev.editorFocusToken + 1 }));
  },
  // Floating panel toggles (debounced to prevent duplicate trigger on capture/bubble)
  toggleSidebar: () => {
    const now = Date.now();
    if (now - lastToggleSidebarTime < 180) return;
    lastToggleSidebarTime = now;
    setStore(prev => {
      const nextVisible = !prev.sidebarVisible;
      if (!nextVisible) {
        if (typeof document !== 'undefined' && document.activeElement instanceof HTMLElement) {
          document.activeElement.blur();
        }
        return {
          sidebarVisible: false,
          editorFocusToken: prev.editorFocusToken + 1,
        };
      }
      return { sidebarVisible: true };
    });
  },
  toggleChat: () => {
    const now = Date.now();
    if (now - lastToggleChatTime < 180) return;
    lastToggleChatTime = now;
    setStore(prev => {
      const nextVisible = !prev.chatVisible;
      if (!nextVisible) {
        if (typeof document !== 'undefined' && document.activeElement instanceof HTMLElement) {
          document.activeElement.blur();
        }
        return {
          chatVisible: false,
          editorFocusToken: prev.editorFocusToken + 1,
        };
      }
      return { chatVisible: true };
    });
  },
  toggleTerminal: () => {
    const now = Date.now();
    if (now - lastToggleTerminalTime < 180) return;
    lastToggleTerminalTime = now;
    setStore(prev => {
      const nextVisible = !prev.terminalVisible;
      if (!nextVisible) {
        if (typeof document !== 'undefined' && document.activeElement instanceof HTMLElement) {
          document.activeElement.blur();
        }
        return {
          terminalVisible: false,
          editorFocusToken: prev.editorFocusToken + 1,
        };
      }
      return { terminalVisible: true };
    });
  },
  setSidebarVisible: (v: boolean) => {
    setStore(prev => {
      if (!v && prev.sidebarVisible) {
        if (typeof document !== 'undefined' && document.activeElement instanceof HTMLElement) {
          document.activeElement.blur();
        }
        return {
          sidebarVisible: false,
          editorFocusToken: prev.editorFocusToken + 1,
        };
      }
      return { sidebarVisible: v };
    });
  },
  setChatVisible: (v: boolean) => {
    setStore(prev => {
      if (!v && prev.chatVisible) {
        if (typeof document !== 'undefined' && document.activeElement instanceof HTMLElement) {
          document.activeElement.blur();
        }
        return {
          chatVisible: false,
          editorFocusToken: prev.editorFocusToken + 1,
        };
      }
      return { chatVisible: v };
    });
  },
  setTerminalVisible: (v: boolean) => {
    setStore(prev => {
      if (!v && prev.terminalVisible) {
        if (typeof document !== 'undefined' && document.activeElement instanceof HTMLElement) {
          document.activeElement.blur();
        }
        return {
          terminalVisible: false,
          editorFocusToken: prev.editorFocusToken + 1,
        };
      }
      return { terminalVisible: v };
    });
  },
  focusSidebar: () => {
    setStore(prev => ({ sidebarFocusToken: prev.sidebarFocusToken + 1 }));
  },
  openPasswordPrompt: (
    filePath: string,
    error?: string,
    targetType: 'file' | 'directory' = 'file',
    source?: 'sidebar' | 'canvas',
  ) => {
    const determinedSource = source || (targetType === 'directory' ? 'sidebar' : 'canvas');
    setStore({
      passwordPrompt: {
        open: true,
        filePath,
        targetType,
        source: determinedSource,
        error,
        loading: false,
      },
    });
  },
  closePasswordPrompt: () => {
    if (typeof document !== 'undefined' && document.activeElement instanceof HTMLElement) {
      document.activeElement.blur();
    }
    const current = currentState;
    const shouldReturnToSidebar =
      current.sidebarVisible &&
      (current.passwordPrompt.source === 'sidebar' || current.passwordPrompt.targetType === 'directory');
    setStore(prev => ({
      passwordPrompt: {
        open: false,
        filePath: '',
        targetType: undefined,
        source: undefined,
        error: undefined,
        loading: false,
      },
      ...(shouldReturnToSidebar
        ? { sidebarFocusToken: prev.sidebarFocusToken + 1 }
        : { editorFocusToken: prev.editorFocusToken + 1 }),
    }));
  },
  submitPasswordPrompt: async (password: string): Promise<boolean> => {
    const { filePath, targetType, source } = currentState.passwordPrompt;
    if (!filePath) return false;
    setStore(prev => ({
      passwordPrompt: { ...prev.passwordPrompt, loading: true, error: undefined },
    }));
    try {
      const shouldReturnToSidebar =
        currentState.sidebarVisible &&
        (source === 'sidebar' || targetType === 'directory');
      const focusUpdate = shouldReturnToSidebar
        ? { sidebarFocusToken: currentState.sidebarFocusToken + 1 }
        : { editorFocusToken: currentState.editorFocusToken + 1 };

      if (targetType === 'directory') {
        const items = await bridge.listDirectory(filePath, password);
        const filtered = currentState.showDotfiles ? items : items.filter(i => !i.name.startsWith('.'));
        const sorted: FileSystemItem[] = filtered.map(i => ({
          name: i.name,
          path: `${filePath.replace(/\/$/, '')}/${i.name}`,
          type: (i.isDir ? 'folder' : 'file') as 'file' | 'folder',
          size: i.size,
        })).sort((a, b) => {
          if (a.type === 'folder' && b.type === 'file') return -1;
          if (a.type === 'file' && b.type === 'folder') return 1;
          return a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' });
        });
        setStore(prev => ({
          directoryContent: sorted,
          passwordPrompt: { open: false, filePath: '', loading: false },
          ...focusUpdate,
        }));
        if (typeof window !== 'undefined') {
          window.dispatchEvent(new CustomEvent('agent_sudo_unlocked', { detail: { path: filePath, targetType } }));
        }
        return true;
      }

      // Target is a file: read with password and open/update as editable
      const content = await bridge.readFile(filePath, undefined, undefined, password);
      const meta = metaFromPath(filePath);
      const name = (meta.type === 'image-gallery' || meta.type === 'video-gallery')
        ? galleryFolderLabel(filePath)
        : meta.name;
      const type = meta.type;
      const language = meta.language;

      const existing = currentState.panes.find(p => p.id === filePath);
      if (existing) {
        setStore(prev => ({
          panes: prev.panes.map(p => p.id === filePath ? { ...p, content, sudoPassword: password, isReadOnly: false, isUnsaved: false } : p),
          activePaneId: filePath,
          activeOpenFile: filePath,
          openFileContents: { ...prev.openFileContents, [filePath]: content },
          passwordPrompt: { open: false, filePath: '', loading: false },
          ...focusUpdate,
        }));
      } else {
        const newPane: FilePane = {
          id: filePath,
          name,
          path: filePath,
          type,
          content,
          language,
          sudoPassword: password,
          isReadOnly: false,
          isUnsaved: false,
        };
        setStore(prev => ({
          panes: [...prev.panes, newPane],
          activePaneId: newPane.id,
          openFiles: prev.openFiles.includes(filePath) ? prev.openFiles : [...prev.openFiles, filePath],
          activeOpenFile: filePath,
          openFileContents: { ...prev.openFileContents, [filePath]: content },
          passwordPrompt: { open: false, filePath: '', loading: false },
          ...focusUpdate,
        }));
      }
      if (typeof window !== 'undefined') {
        window.dispatchEvent(new CustomEvent('agent_sudo_unlocked', { detail: { path: filePath, targetType } }));
      }
      return true;
    } catch (err: any) {
      const msg = typeof err === 'string' ? err : (err?.message || 'Authentication failed');
      setStore(prev => ({
        passwordPrompt: {
          ...prev.passwordPrompt,
          loading: false,
          error: msg.includes('Incorrect password') ? 'Incorrect password. Please try again.' : msg,
        },
      }));
      return false;
    }
  },
  setTerminalHeight: (h: number) => setStore({ terminalHeight: Math.max(80, Math.min(h, 700)) }),
  // Open a directory through the native folder picker and load it as the project.
  openFolderDialog: async () => {
    try {
      const picked = await bridge.openFileDialog({ directory: true, currentFolder: currentState.projectPath });
      if (picked) {
        setStore({ projectPath: picked });
        storeActions.navigateTo(picked);
      }
    } catch (e) {
      console.warn('Open folder error:', e);
    }
  },
  setSidebarWidth: (width: number) => setStore({ sidebarWidth: width }),
  setChatWidth: (width: number) => setStore({ chatWidth: width }),
  setMonacoTheme: (theme: string) => {
    try { localStorage.setItem('hyprcandy_monaco_theme', theme); } catch (_) {}
    setStore({ monacoTheme: theme });
  },

  // Chat sessions
  createSession: () => {
    const newSession = createDefaultSession();
    setStore(prev => ({
      sessions: [newSession, ...prev.sessions],
      activeSessionId: newSession.id,
    }));
    return newSession.id;
  },

  /**
   * Called once a session's first turn completes (see agent-engine.ts). Only
   * takes effect while the title is still auto-assigned — a manual rename
   * (renameSession) always wins and is never overwritten again.
   */
  autoNameSession: (sessionId: string, title: string) => {
    const clean = title.trim();
    if (!clean) return;
    setStore(prev => ({
      sessions: prev.sessions.map(s =>
        s.id === sessionId && s.titleSource !== 'user' ? { ...s, title: clean, titleSource: 'auto' } : s
      ),
    }));
  },

  renameSession: (sessionId: string, title: string) => {
    const clean = title.trim();
    if (!clean) return;
    setStore(prev => ({
      sessions: prev.sessions.map(s =>
        s.id === sessionId ? { ...s, title: clean, titleSource: 'user' } : s
      ),
    }));
  },

  deleteSession: (id: string) => {
    setStore(prev => {
      const filtered = prev.sessions.filter(s => s.id !== id);
      if (filtered.length === 0) {
        const fresh = createDefaultSession();
        return { sessions: [fresh], activeSessionId: fresh.id };
      }
      return {
        sessions: filtered,
        activeSessionId: prev.activeSessionId === id ? filtered[0].id : prev.activeSessionId,
      };
    });
  },

  switchSession: (id: string) => {
    setStore({ activeSessionId: id });
  },

  clearCurrentMessages: () => {
    setStore(prev => {
      const updated = prev.sessions.map(s => {
        if (s.id !== prev.activeSessionId) return s;
        return { ...s, messages: [] };
      });
      return { sessions: updated };
    });
  },

  addMessage: (sessionId: string, msg: Message) => {
    setStore(prev => {
      const updated = prev.sessions.map(s => {
        if (s.id !== sessionId) return s;
        return {
          ...s,
          updatedAt: Date.now(),
          messages: [...s.messages, msg],
        };
      });
      return { sessions: updated };
    });
  },

  updateMessage: (sessionId: string, messageId: string, updater: Partial<Message>) => {
    setStore(prev => {
      const updated = prev.sessions.map(s => {
        if (s.id !== sessionId) return s;
        return {
          ...s,
          messages: s.messages.map(m => m.id === messageId ? { ...m, ...updater } : m),
        };
      });
      return { sessions: updated };
    });
  },

  /**
   * Edit a user message content and truncate all subsequent messages (the
   * agent responses that follow it), so that re-sending starts fresh from
   * that edit point.
   */
  editMessage: (sessionId: string, messageId: string, newContent: string) => {
    setStore(prev => {
      const updated = prev.sessions.map(s => {
        if (s.id !== sessionId) return s;
        const idx = s.messages.findIndex(m => m.id === messageId);
        if (idx === -1) return s;
        const truncated = s.messages.slice(0, idx + 1).map(m =>
          m.id === messageId ? { ...m, content: newContent } : m
        );
        return { ...s, messages: truncated, updatedAt: Date.now() };
      });
      return { sessions: updated };
    });
  },

  updateDiffStatus: (sessionId: string, messageId: string, status: 'accepted' | 'rejected', filePath?: string) => {
    setStore(prev => {
      const updated = prev.sessions.map(s => {
        if (s.id !== sessionId) return s;
        return {
          ...s,
          messages: s.messages.map(m => {
            if (m.id !== messageId) return m;
            const diff = (m.diff && (!filePath || m.diff.filePath === filePath)) ? { ...m.diff, status } : m.diff;
            const diffs = m.diffs?.map(d => (!filePath || d.filePath === filePath) ? { ...d, status } : d);
            return { ...m, diff, diffs };
          }),
        };
      });
      return { sessions: updated };
    });
  },

  /**
   * Register a write_file result as a pending edit — called from
   * agent-engine.ts's poll loop as soon as a write_file tool_result arrives.
   * The file is already on disk (Python writes immediately); this only
   * tracks the snapshot for the accept/reject UI.
   */
  registerPendingFile: (edit: PendingFileEdit) => {
    setStore(prev => ({ pendingFiles: { ...prev.pendingFiles, [edit.path]: edit } }));
  },

  /** Attaches a per-file diff card to a turn — a turn can touch several files. */
  appendDiff: (sessionId: string, messageId: string, diff: DiffData) => {
    setStore(prev => ({
      sessions: prev.sessions.map(s => {
        if (s.id !== sessionId) return s;
        return {
          ...s,
          messages: s.messages.map(m => {
            if (m.id !== messageId) return m;
            const existing = m.diffs || [];
            const withoutSame = existing.filter(d => d.filePath !== diff.filePath);
            return { ...m, diffs: [...withoutSame, diff] };
          }),
        };
      }),
    }));
  },

  refreshPendingFiles: async () => {
    try {
      const res = await bridge.runtimeRequest('/api/files/pending', {}, 'GET');
      const files = (res?.files || []) as Array<any>;
      const map: Record<string, PendingFileEdit> = {};
      for (const f of files) {
        map[f.path] = {
          path: f.path, additions: f.additions, deletions: f.deletions,
          isNew: f.is_new, oldContent: f.old_content, newContent: f.new_content,
          timestamp: f.timestamp,
        };
      }
      setStore({ pendingFiles: map });
    } catch { /* runtime not up yet — fine, list stays empty */ }
  },

  /**
   * Diffs live inside per-message `diff`/`diffs`/`blocks` fields, but accept
   * /reject can originate from the global pending-files bar which has no
   * reference back to which message/session a file's diff card lives in.
   * Sweep every session's messages and update any diff card matching this
   * path — this is what keeps a DiffWidget's buttons in sync (Open + a kept
   * /undone indicator, instead of Keep/Undo staying visible) no matter which
   * UI surface actually performed the accept/reject.
   */
  syncDiffStatusEverywhere: (path: string, status: 'accepted' | 'rejected') => {
    setStore(prev => ({
      sessions: prev.sessions.map(s => ({
        ...s,
        messages: s.messages.map(m => {
          const touchesPath = (m.diff?.filePath === path) || m.diffs?.some(d => d.filePath === path)
            || m.blocks?.some(b => b.type === 'diff' && b.diff.filePath === path);
          if (!touchesPath) return m;
          return {
            ...m,
            diff: m.diff && m.diff.filePath === path ? { ...m.diff, status } : m.diff,
            diffs: m.diffs?.map(d => d.filePath === path ? { ...d, status } : d),
            blocks: m.blocks?.map(b => b.type === 'diff' && b.diff.filePath === path
              ? { ...b, diff: { ...b.diff, status } } : b),
          };
        }),
      })),
    }));
  },

  acceptFile: async (path: string) => {
    setStore(prev => {
      const next = { ...prev.pendingFiles };
      delete next[path];
      return { pendingFiles: next };
    });
    storeActions.syncDiffStatusEverywhere(path, 'accepted');
    try { await bridge.runtimeRequest('/api/files/accept', { path }); } catch { /* best-effort */ }
  },

  rejectFile: async (path: string) => {
    const edit = getStore().pendingFiles[path];
    setStore(prev => {
      const next = { ...prev.pendingFiles };
      delete next[path];
      return { pendingFiles: next };
    });
    storeActions.syncDiffStatusEverywhere(path, 'rejected');
    try { await bridge.runtimeRequest('/api/files/reject', { path }); } catch { /* best-effort */ }
    // If the reverted file is open in a pane, refresh its content from disk.
    if (edit) {
      const pane = getStore().panes.find(p => p.path === path);
      if (pane) {
        try {
          const content = await bridge.readFile(path);
          setStore(prev => ({ panes: prev.panes.map(p => p.id === pane.id ? { ...p, content, isUnsaved: false } : p) }));
        } catch { /* best-effort */ }
      }
    }
  },

  acceptAllFiles: async () => {
    const paths = Object.keys(getStore().pendingFiles);
    setStore({ pendingFiles: {} });
    for (const path of paths) storeActions.syncDiffStatusEverywhere(path, 'accepted');
    try { await bridge.runtimeRequest('/api/files/accept-all', {}); } catch { /* best-effort */ }
  },

  rejectAllFiles: async () => {
    const paths = Object.keys(getStore().pendingFiles);
    setStore({ pendingFiles: {} });
    for (const path of paths) storeActions.syncDiffStatusEverywhere(path, 'rejected');
    try { await bridge.runtimeRequest('/api/files/reject-all', {}); } catch { /* best-effort */ }
    for (const path of paths) {
      const pane = getStore().panes.find(p => p.path === path);
      if (!pane) continue;
      try {
        const content = await bridge.readFile(path);
        setStore(prev => ({ panes: prev.panes.map(p => p.id === pane.id ? { ...p, content, isUnsaved: false } : p) }));
      } catch { /* best-effort */ }
    }
  },

  /**
   * Roll a completed turn's file changes back to their pre-turn state (§3.7).
   * The Python runtime keeps a per-turn snapshot of every file the turn wrote
   * (see tools.CURRENT_TURN_ID / TURN_EDITS); this asks it to restore them, then
   * reflects the rollback in the UI — the turn's diff cards flip to "reverted",
   * the files leave the pending bar, and any open editor reloads from disk.
   */
  revertTurn: async (sessionId: string, messageId: string) => {
    const msg = getStore().sessions.find(s => s.id === sessionId)?.messages.find(m => m.id === messageId);
    if (!msg?.turnId) return;
    const paths = new Set<string>();
    msg.blocks?.forEach(b => { if (b.type === 'diff') paths.add(b.diff.filePath); });
    msg.diffs?.forEach(d => paths.add(d.filePath));
    let res: any;
    try { res = await bridge.runtimeRequest('/api/turns/revert', { turn_id: msg.turnId }); } catch { return; }
    if (!res?.ok) return;
    setStore(prev => ({
      pendingFiles: Object.fromEntries(Object.entries(prev.pendingFiles).filter(([p]) => !paths.has(p))),
      sessions: prev.sessions.map(s => s.id !== sessionId ? s : { ...s, messages: s.messages.map(m => m.id !== messageId ? m : {
        ...m,
        diff: m.diff ? { ...m.diff, status: 'rejected' as const } : m.diff,
        diffs: m.diffs?.map(d => ({ ...d, status: 'rejected' as const })),
        blocks: m.blocks?.map(b => b.type === 'diff' ? { ...b, diff: { ...b.diff, status: 'rejected' as const } } : b),
      }) }),
    }));
    for (const path of paths) {
      const pane = getStore().panes.find(p => p.path === path);
      if (!pane) continue;
      try {
        const content = await bridge.readFile(path);
        setStore(prev => ({ panes: prev.panes.map(p => p.id === pane.id ? { ...p, content, isUnsaved: false } : p) }));
      } catch { /* best-effort */ }
    }
  },

  /**
   * Revert every assistant turn at/after `fromIndex` — run just before an
   * edit&resend truncates those messages, so the workspace rolls back to the
   * state prior to the edited prompt. Newest-first so each
   * turn's snapshot restores cleanly; best-effort per turn.
   */
  revertTurnsAfter: async (sessionId: string, fromIndex: number) => {
    const msgs = getStore().sessions.find(s => s.id === sessionId)?.messages || [];
    const doomed = msgs.slice(fromIndex);
    const paths = new Set<string>();
    for (const m of doomed) {
      m.blocks?.forEach(b => { if (b.type === 'diff') paths.add(b.diff.filePath); });
      m.diffs?.forEach(d => paths.add(d.filePath));
    }
    const turnIds = doomed.filter(m => m.role === 'assistant' && m.turnId).map(m => m.turnId as string).reverse();
    for (const turnId of turnIds) {
      try { await bridge.runtimeRequest('/api/turns/revert', { turn_id: turnId }); } catch { /* best-effort */ }
    }
    await storeActions.refreshPendingFiles();
    for (const path of paths) {
      const pane = getStore().panes.find(p => p.path === path);
      if (!pane) continue;
      try {
        const content = await bridge.readFile(path);
        setStore(prev => ({ panes: prev.panes.map(p => p.id === pane.id ? { ...p, content, isUnsaved: false } : p) }));
      } catch { /* best-effort */ }
    }
  },

  /** Opens a live file:// preview of a web page/asset in a new Canvas pane. */
  openPreview: (path: string, name?: string) => {
    setStore(prev => {
      const id = `preview_${path}`;
      const existing = prev.panes.find(p => p.id === id);
      if (existing) return { activePaneId: id };
      const pane: FilePane = {
        id, name: name || path.split('/').pop() || path, path,
        type: 'preview', content: '',
      };
      return { panes: [...prev.panes, pane], activePaneId: id };
    });
  },

  /** Navigate a web-preview pane to a new URL (address bar / agent open). */
  navigatePreview: (id: string, url: string) => {
    setStore(prev => ({
      panes: prev.panes.map(p => p.id === id
        ? { ...p, path: url, name: url.replace(/^https?:\/\//, '') || p.name }
        : p),
    }));
  },

  updateCommandStatus: (sessionId: string, messageId: string, updater: Partial<CommandData>) => {
    setStore(prev => {
      const updated = prev.sessions.map(s => {
        if (s.id !== sessionId) return s;
        return {
          ...s,
          messages: s.messages.map(m => {
            if (m.id === messageId && m.command) {
              return { ...m, command: { ...m.command, ...updater } };
            }
            return m;
          }),
        };
      });
      return { sessions: updated };
    });
  },

  // Canvas / Pane Management (Matching CandyCode)
  openPane: (pane: FilePane) => {
    setStore(prev => {
      const exists = prev.panes.find(p => p.id === pane.id);
      if (exists) {
        return { activePaneId: pane.id };
      }
      return {
        panes: [...prev.panes, pane],
        activePaneId: pane.id,
      };
    });
  },

  closePane: (id: string) => {
    setStore(prev => {
      const index = prev.panes.findIndex(p => p.id === id);
      if (index === -1) return {};
      const newPanes = prev.panes.filter(p => p.id !== id);
      let newActiveId = prev.activePaneId;
      if (prev.activePaneId === id) {
        if (newPanes.length > 0) {
          const nextIndex = Math.min(index, newPanes.length - 1);
          newActiveId = newPanes[nextIndex].id;
        } else {
          newActiveId = null;
        }
      }
      return {
        panes: newPanes,
        activePaneId: newActiveId,
        openFiles: prev.openFiles.filter(f => f !== id),
        activeOpenFile: newActiveId,
      };
    });
  },

  /** Close a set of panes at once (tab context-menu bulk actions), choosing a
   * sensible surviving active pane. Mirrors closePane's bookkeeping. */
  closePanes: (ids: string[]) => {
    if (!ids.length) return;
    const idSet = new Set(ids);
    setStore(prev => {
      const remaining = prev.panes.filter(p => !idSet.has(p.id));
      let newActiveId = prev.activePaneId;
      if (newActiveId && idSet.has(newActiveId)) {
        newActiveId = remaining.length ? remaining[remaining.length - 1].id : null;
      }
      return {
        panes: remaining,
        activePaneId: newActiveId,
        activeOpenFile: newActiveId,
        openFiles: prev.openFiles.filter(f => !idSet.has(f)),
      };
    });
  },

  closeOtherPanes: (id: string) => {
    const ids = getStore().panes.filter(p => p.id !== id).map(p => p.id);
    storeActions.closePanes(ids);
    storeActions.setActivePane(id);
  },

  closePanesToRight: (id: string) => {
    const panes = getStore().panes;
    const idx = panes.findIndex(p => p.id === id);
    if (idx === -1) return;
    storeActions.closePanes(panes.slice(idx + 1).map(p => p.id));
  },

  closeAllPanes: () => {
    storeActions.closePanes(getStore().panes.map(p => p.id));
  },

  /** Close every pane with no unsaved edits (keeps the dirty ones). */
  closeSavedPanes: () => {
    storeActions.closePanes(getStore().panes.filter(p => !p.isUnsaved).map(p => p.id));
  },

  /** Drag-to-rearrange for the Canvas tab row. */
  reorderPanes: (draggedId: string, targetId: string) => {
    if (draggedId === targetId) return;
    setStore(prev => {
      const from = prev.panes.findIndex(p => p.id === draggedId);
      const to = prev.panes.findIndex(p => p.id === targetId);
      if (from === -1 || to === -1) return {};
      const next = [...prev.panes];
      const [moved] = next.splice(from, 1);
      next.splice(to, 0, moved);
      return { panes: next };
    });
  },

  setActivePane: (id: string | null) => {
    setStore({ activePaneId: id, activeOpenFile: id });
  },

  // Cycle the active canvas tab (Ctrl+Tab forward, Ctrl+Shift+Tab back).
  // Wraps around the full pane list, including non-code canvases.
  cycleActivePane: (direction: 1 | -1) => {
    setStore(prev => {
      const panes = prev.panes;
      if (panes.length < 2) return {};
      const idx = panes.findIndex(p => p.id === prev.activePaneId);
      const next = panes[(((idx + direction) % panes.length) + panes.length) % panes.length];
      return { activePaneId: next.id, activeOpenFile: next.id };
    });
  },

  updatePaneContent: (id: string, content: string) => {
    setStore(prev => ({
      panes: prev.panes.map(p => p.id === id ? {
        ...p,
        content,
        isUnsaved: p.savedContent !== undefined ? content !== p.savedContent : true,
      } : p),
      openFileContents: { ...prev.openFileContents, [id]: content },
    }));
  },

  /** Remembers cursor/scroll position per pane so re-opening or switching
   * back to a tab restores exactly where you left off, instead of always
   * landing at line 1. Persistence is already debounced (schedulePersist),
   * so frequent cursor moves coalesce into one write rather than one per
   * keystroke. */
  setPaneViewState: (id: string, viewState: { cursorPosition?: { lineNumber: number; column: number }; scrollTop?: number }) => {
    setStore(prev => ({
      panes: prev.panes.map(p => p.id === id ? { ...p, ...viewState } : p),
    }));
  },

  /** Per-tab code/preview toggle for markdown files (the floating canvas pill).
   *  Stored on the pane so each tab remembers its own view across switches. */
  setPaneMdPreview: (id: string, on: boolean) => {
    setStore(prev => ({
      panes: prev.panes.map(p => p.id === id ? { ...p, mdPreview: on } : p),
    }));
  },

  // Coalescing refresh of the git status map. Runs at most one `git status`
  // at a time; a request arriving mid-flight sets a flag so the next loop
  // iteration picks up the newer on-disk state instead of racing.
  refreshGitStatus: (() => {
    let inFlight = false;
    let queued = false;
    return async () => {
      if (inFlight) { queued = true; return; }
      inFlight = true;
      try {
        do {
          queued = false;
          const root = getStore().projectPath;
          if (!root) {
            if (Object.keys(getStore().gitStatus).length) setStore({ gitStatus: {} });
            continue;
          }
          const { map, isRepo } = await fetchGitStatus(root);
          setStore({ gitStatus: isRepo ? map : {} });
        } while (queued);
      } finally {
        inFlight = false;
      }
    };
  })(),

  setFileError: (path: string | undefined, hasError: boolean) => {
    if (!path) return;
    if (!!getStore().errorFiles[path] === hasError) return;
    const next = { ...getStore().errorFiles };
    if (hasError) next[path] = true; else delete next[path];
    setStore({ errorFiles: next });
  },

  saveFile: async (paneId: string) => {
    const pane = currentState.panes.find(p => p.id === paneId);
    if (!pane) return;
    if (!pane.path || !pane.path.startsWith('/')) {
      await storeActions.saveFileAs(paneId);
      return;
    }
    // Suppress inotify / statPoll echo for 3.5s so our own write doesn't trigger externalChanged
    localWriteSuppressions.set(pane.path, Date.now() + 3500);
    localSaveInFlight.add(pane.path);
    // Optimistically clear isUnsaved & externalChanged immediately so UI reflects saved state instantly
    setStore(prev => ({
      panes: prev.panes.map(p => p.id === paneId ? { ...p, isUnsaved: false, savedContent: pane.content, externalChanged: false } : p),
    }));
    try {
      const kind = officeKindOf(pane.type);
      let res: any;
      if (kind) {
        const { encodeOfficeBytes } = await import('./components/office/officeInterop');
        const bytes = await encodeOfficeBytes(kind, pane.content, pane.path);
        res = bytes
          ? await bridge.writeBinaryFile(pane.path, arrayBufferToBase64(bytes.buffer as ArrayBuffer), pane.sudoPassword)
          : await bridge.writeFile(pane.path, encodeOfficeText(kind, pane.content), pane.sudoPassword);
      } else {
        res = await bridge.writeFile(pane.path, pane.content, pane.sudoPassword);
      }
      if (res && res.success !== false) {
        // Clear diskMtime so the next poll re-baselines against our own write
        // instead of mistaking it for an external edit and reloading.
        setStore(prev => ({
          panes: prev.panes.map(p => p.id === paneId ? { ...p, isUnsaved: false, savedContent: pane.content, diskMtime: undefined, externalChanged: false } : p),
        }));
        storeActions.refreshGitStatus();
      }
    } catch (e: any) {
      localWriteSuppressions.delete(pane.path);
      // Revert unsaved status on write error
      setStore(prev => ({
        panes: prev.panes.map(p => p.id === paneId ? { ...p, isUnsaved: true } : p),
      }));
      const msg = String(e?.message || e || '');
      if (msg.includes('PERMISSION_DENIED') || msg.includes('Permission denied') || msg.includes('EACCES')) {
        storeActions.openPasswordPrompt(pane.path, undefined, 'file', 'canvas');
      }
      console.error('Failed to save file:', e);
    } finally {
      localSaveInFlight.delete(pane.path);
    }
  },

  /**
   * Save As: prompt the host save dialog (zenity --save), write the pane's
   * current content to the chosen path, then REDIRECT the tab to that new path
   * (retitle, re-derive editor mode, clear the dirty flag). The original file
   * (if any) is left untouched on disk.
   */
  saveFileAs: async (paneId: string) => {
    const pane = getStore().panes.find(p => p.id === paneId);
    if (!pane) return;
    const dirOf = (p: string) => p.slice(0, p.lastIndexOf('/'));
    const currentFolder = (pane.path && pane.path.startsWith('/') ? dirOf(pane.path) : '') || undefined;
    let newPath: string | null = null;
    try {
      newPath = await bridge.saveFileDialog({ currentFolder, suggestedName: pane.name, title: 'Save As' });
    } catch (e) { console.warn('saveFileAs dialog failed:', e); return; }
    if (!newPath) return;
    const kind = officeKindOf(pane.type);
    try {
      let res: any;
      if (kind) {
        const { encodeOfficeBytes } = await import('./components/office/officeInterop');
        const bytes = await encodeOfficeBytes(kind, pane.content, newPath);
        res = bytes
          ? await bridge.writeBinaryFile(newPath, arrayBufferToBase64(bytes.buffer as ArrayBuffer))
          : await bridge.writeFile(newPath, encodeOfficeText(kind, pane.content));
      } else {
        res = await bridge.writeFile(newPath, pane.content);
      }
      if (!res || res.success === false) return;
    } catch (e) { console.error('Failed to save-as file:', e); return; }
    const meta = metaFromPath(newPath);
    const newBinary = !!(kind && isBinaryOfficePath(newPath, kind));
    setStore(prev => ({
      panes: prev.panes.map(p => p.id === paneId ? {
        ...p, path: newPath, name: (meta.type === 'image-gallery' || meta.type === 'video-gallery') ? galleryFolderLabel(newPath) : meta.name, type: meta.type, language: meta.language,
        isUnsaved: false, savedContent: pane.content, diskMtime: undefined, externalChanged: false, officeBinary: newBinary || undefined,
      } : p),
      activePaneId: paneId,
      openFiles: prev.openFiles.includes(newPath) ? prev.openFiles : [...prev.openFiles, newPath],
      openFileContents: { ...prev.openFileContents, [paneId]: pane.content },
    }));
    // Nudge the explorer so the new file shows, and refresh git badges.
    setStore(prev => ({ fsRev: prev.fsRev + 1 }));
    storeActions.refreshGitStatus();
  },

  /**
   * Re-scan a folder and refresh every image/video gallery tab pointing into it,
   * so a copy/move/delete/rename done from the gallery's own thumbnail context
   * menu updates its tiles at once instead of waiting for the tab to reopen.
   */
  refreshMediaGalleries: async (dirPath: string): Promise<void> => {
    const dir = (dirPath || '').replace(/\/+$/, '') || '/';
    let items: Array<{ name: string; isDir: boolean; size: number }>;
    try {
      items = await bridge.listDirectory(dir);
    } catch {
      return; // folder unreadable or gone -- leave the tiles as they are
    }
    setStore(prev => ({
      panes: prev.panes.map(p => {
        if (p.type !== 'image-gallery' && p.type !== 'video-gallery') return p;
        const panePath = p.path || '';
        const pdir = (panePath.slice(0, panePath.lastIndexOf('/')) || '/').replace(/\/+$/, '');
        if (pdir !== dir) return p;
        // An empty listing is a real result (the last picture was deleted or moved
        // out), so it must clear the grid rather than leave dead tiles behind.
        return { ...p, data: buildGalleryItems(dir, p.type, items) };
      }),
    }));
  },

  /**
   * Rename a file/folder on disk (mv) and repoint every open pane that tracked
   * the old path (exact match, or any descendant of a renamed folder).
   */
  renamePath: async (oldPath: string, newPath: string): Promise<boolean> => {
    if (!oldPath || !newPath || oldPath === newPath) return false;
    const sq = (s: string) => `'` + s.replace(/'/g, `'\\''`) + `'`;
    try {
      await bridge.execCommand(`mv ${sq(oldPath)} ${sq(newPath)}`);
    } catch (e) { console.error('rename failed:', e); return false; }
    const prefix = oldPath + '/';
    setStore(prev => ({
      panes: prev.panes.map(p => {
        if (p.path === oldPath) {
          return { ...p, path: newPath, name: paneLabelAfterMove(p, newPath), diskMtime: undefined };
        }
        if (p.path && p.path.startsWith(prefix)) {
          const np = newPath + p.path.slice(oldPath.length);
          return { ...p, path: np, name: paneLabelAfterMove(p, np), diskMtime: undefined };
        }
        return p;
      }),
    }));
    storeActions.refreshGitStatus();
    return true;
  },

  /**
   * Re-point open panes from oldPath to newPath WITHOUT touching disk. Used after a
   * copy/move that already moved the bytes via runCopyMove (folder merge), so the
   * same tab remapping renamePath applies still happens. Mirrors renamePath's mapping.
   */
  repointPath: (oldPath: string, newPath: string): void => {
    if (!oldPath || !newPath || oldPath === newPath) return;
    const prefix = oldPath + '/';
    setStore(prev => ({
      panes: prev.panes.map(p => {
        if (p.path === oldPath) return { ...p, path: newPath, name: paneLabelAfterMove(p, newPath), diskMtime: undefined };
        if (p.path && p.path.startsWith(prefix)) {
          const np = newPath + p.path.slice(oldPath.length);
          return { ...p, path: np, name: paneLabelAfterMove(p, np), diskMtime: undefined };
        }
        return p;
      }),
    }));
    storeActions.refreshGitStatus();
  },

  /** Reload a single open pane's content straight from disk, clearing the
   * unsaved + external-change flags. Used when the user accepts an on-disk
   * edit that landed while their tab was dirty. */
  reloadPaneFromDisk: async (id: string) => {
    const pane = getStore().panes.find(p => p.id === id);
    if (!pane?.path) return;
    try {
      const content = await bridge.readFile(pane.path);
      setStore(prev => ({
        panes: prev.panes.map(p => p.id === id ? { ...p, content, isUnsaved: false, externalChanged: false, diskMtime: undefined } : p),
        openFileContents: { ...prev.openFileContents, [id]: content },
      }));
    } catch (e) { console.warn('reloadPaneFromDisk failed:', e); }
  },

  /**
   * Poll open text-backed editors for external on-disk changes (focus + a
   * coalescing interval call this). A clean tab reloads silently from disk so
   * Monaco shows the new content; a dirty tab is left untouched and only
   * flagged (externalChanged) so the user's unsaved work is never clobbered.
   * The first probe per tab just records a baseline mtime without acting.
   */
  pollFilesystem: (() => {
    let inFlight = false;
    return async () => {
      if (inFlight) return;
      const st = getStore();
      const editable = st.panes.filter(p => p.path && (p.type === 'code' || p.type === 'markdown'));
      if (!editable.length) return;
      inFlight = true;
      try {
        const paths = Array.from(new Set(editable.map(p => p.path!)));
        const res = await bridge.statFiles(paths, []);
        const now = Date.now();
        for (const p of editable) {
          const m = res[p.path!];
          if (m === undefined || m === 0) continue;
          if (localWriteSuppressions.has(p.path!) && localWriteSuppressions.get(p.path!)! > now) {
            setStore(prev => ({ panes: prev.panes.map(x => x.id === p.id ? { ...x, diskMtime: m } : x) }));
            continue;
          }
          if (localSaveInFlight.has(p.path!)) continue;
          if (p.diskMtime === undefined) {
            setStore(prev => ({ panes: prev.panes.map(x => x.id === p.id ? { ...x, diskMtime: m } : x) }));
            continue;
          }
          if (m === p.diskMtime) continue;
          if (p.isUnsaved) {
            setStore(prev => ({ panes: prev.panes.map(x => x.id === p.id ? { ...x, externalChanged: true } : x) }));
          } else {
            try {
              const content = await bridge.readFile(p.path!);
              setStore(prev => ({
                panes: prev.panes.map(x => x.id === p.id ? { ...x, content, isUnsaved: false, externalChanged: false, diskMtime: m } : x),
                openFileContents: { ...prev.openFileContents, [p.id]: content },
              }));
            } catch { /* file may be gone; retry next poll */ }
          }
        }
      } catch { /* best-effort: loopback offline */ }
      finally { inFlight = false; }
    };
  })(),

  /**
   * Apply a batch of inotify-reported paths (drained from the loopback server):
   * reload/flag open editors whose exact file changed, and record the touched
   * directories so the explorer refreshes just those (see the Sidebar fsRev
   * effect). This is the instant fast path; the mtime poll stays as the net for
   * dirs/files inotify isn't watching (e.g. when inotifywait is unavailable).
   */
  handleFsEvents: async (paths: string[]) => {
    if (!paths || !paths.length) return;
    const changed = new Set(paths);
    const st = getStore();
    const now = Date.now();
    for (const p of st.panes) {
      if (!p.path || !changed.has(p.path)) continue;
      if (localWriteSuppressions.has(p.path) && localWriteSuppressions.get(p.path)! > now) {
        continue;
      }
      if (localSaveInFlight.has(p.path)) continue;
      if (p.type !== 'code' && p.type !== 'markdown') continue;
      if (p.isUnsaved) {
        setStore(prev => ({ panes: prev.panes.map(x => x.id === p.id ? { ...x, externalChanged: true } : x) }));
      } else {
        try {
          const content = await bridge.readFile(p.path);
          setStore(prev => ({
            panes: prev.panes.map(x => x.id === p.id ? { ...x, content, isUnsaved: false, externalChanged: false, diskMtime: undefined } : x),
            openFileContents: { ...prev.openFileContents, [p.id]: content },
          }));
        } catch { /* file may be gone */ }
      }
    }
    const dirty: Record<string, true> = {};
    for (const path of paths) {
      dirty[path.slice(0, path.lastIndexOf('/')) || '/'] = true;
      dirty[path] = true; // a watched dir that itself moved/created matches by its own path
    }
    setStore(prev => ({ fsDirtyDirs: dirty, fsRev: prev.fsRev + 1 }));

    // A media gallery tab holds a folder snapshot taken when it opened, so a file
    // added or removed anywhere in that folder has to re-scan it. Done here rather
    // than in MediaGallery so background (unmounted) gallery tabs stay current.
    const galleryDirs = new Set<string>();
    for (const p of st.panes) {
      if (p.type !== 'image-gallery' && p.type !== 'video-gallery') continue;
      const dir = parentDirOfPath(p.path || '');
      if (dirty[dir] || dirty[`${dir}/`]) galleryDirs.add(dir);
    }
    for (const dir of Array.from(galleryDirs)) void storeActions.refreshMediaGalleries(dir);
  },

  createNewFile: () => {
    setStore(prev => {
      const id = allocUntitledId(prev.panes, 'ts');
      const newPane: FilePane = {
        id,
        name: id,
        type: 'code',
        content: '',
        language: 'typescript',
        isUnsaved: true,
      };
      return { panes: [...prev.panes, newPane], activePaneId: id };
    });
  },

  // Office-suite "New File" surfaces. Each adopts the canvas's universal native
  // extension so a Save writes a format any office suite opens: documents are
  // Word-HTML `.doc` (text), spreadsheets `.xlsx` (binary, encoded from the text
  // master on save via officeInterop).
  createOfficeFile: async (format: NewFileFormat) => {
    if (format === 'code') { storeActions.createNewFile(); return; }
    if (format === 'pdf') {
      try {
        const picked = await bridge.openFileDialog({ directory: false });
        if (picked) storeActions.openFileByPath(picked);
      } catch (e) { console.warn('open PDF failed:', e); }
      return;
    }
    let ext = 'doc';
    let type: FilePaneType = 'document', language = 'markdown', content = '';
    let officeBinary: boolean | undefined;
    if (format === 'spreadsheet') {
      ext = 'xlsx';
      type = 'spreadsheet'; language = 'plaintext';
      content = 'A,B,C\n1,2,3\n,,\n';
      officeBinary = true;
    } else {
      ext = 'doc';
      language = 'html';
      content = '<h1>Untitled Document</h1>\n<p>Start writing, or ask the agent to draft a section.</p>\n';
    }
    setStore(prev => {
      const id = allocUntitledId(prev.panes, ext);
      const newPane: FilePane = { id, name: id, type, content, language, isUnsaved: true, officeMode: 'office', ...(officeBinary ? { officeBinary: true } : {}) };
      return { panes: [...prev.panes, newPane], activePaneId: id };
    });
  },

  /** Toggle an office canvas between its WYSIWYG view and the agent-editable text master. */
  setOfficeMode: (paneId: string, mode: 'source' | 'office') => {
    setStore(prev => ({
      panes: prev.panes.map(p => p.id === paneId ? { ...p, officeMode: mode } : p),
    }));
  },

  /** Persist view-only canvas settings (zoom, ruler unit, active sheet tab).
   *  These are chrome preferences, not document content, so they never flip
   *  isUnsaved — but they ride the whole-pane persisted snapshot, so a pane
   *  reopens exactly as the user left it across tab switches and reloads. */
  setOfficeViewSetting: (paneId: string, patch: { officeZoom?: number; officeRulerUnit?: 'cm' | 'in'; officeSheetActive?: number }) => {
    setStore(prev => ({
      panes: prev.panes.map(p => p.id === paneId ? { ...p, ...patch } : p),
    }));
  },

  /**
   * Open the custom CUPS print dialog (OfficePrintDialog) for an office pane.
   * The pane's text master is handed over so the dialog can materialize a
   * print-ready file (converted to PDF where a converter exists, else HTML).
   */
  printOffice: (paneId: string) => {
    const pane = getStore().panes.find(p => p.id === paneId);
    if (!pane) return;
    const kind = officeKindOf(pane.type);
    if (!kind) return;
    storeActions.requestPrint({ kind, path: pane.path, master: pane.content, title: pane.name });
  },

  /** Broadcast a print request; OfficePrintDialog (mounted in App) listens for it. */
  requestPrint: (req: PrintRequest) => {
    window.dispatchEvent(new CustomEvent<PrintRequest>('office:print', { detail: req }));
  },

  openFileByPath: async (filePath: string) => {
    // Normalize path: resolve ~ to user home
    let targetPath = filePath.trim();
    if (targetPath.startsWith("~/")) {
      const home = (window as any).__hyprcandyHome || "/home/king";
      targetPath = home + targetPath.slice(1);
    } else if (targetPath === "~") {
      targetPath = (window as any).__hyprcandyHome || "/home/king";
    }

    // If relative path, try resolving against open project paths, diffs, or recent files
    if (!targetPath.startsWith("/") && !targetPath.startsWith("http")) {
      const diffPaths: string[] = [];
      currentState.sessions.forEach(s => {
        s.messages.forEach(m => {
          (m.diffs || []).forEach(d => {
            if (d.filePath) diffPaths.push(d.filePath);
          });
        });
      });
      const recentCandidates = [
        ...diffPaths,
        ...Object.keys(currentState.pendingFiles || {}),
        ...currentState.openFiles,
        ...currentState.panes.map(p => p.id),
      ];
      const match = recentCandidates.find(c => c.endsWith("/" + targetPath) || c === targetPath);
      if (match) {
        targetPath = match;
      } else {
        const home = (window as any).__hyprcandyHome || "/home/king";
        targetPath = `${home}/.hyprcandy/${targetPath}`;
      }
    }
    filePath = targetPath;

    const meta = metaFromPath(filePath);
    const isGalleryType = meta.type === 'image-gallery' || meta.type === 'video-gallery';

    // A media gallery tab stands for its whole folder, so opening any other
    // picture or clip from that folder reuses the existing tab (re-pointed at the
    // newly clicked file) instead of stacking duplicate "Screenshots" tabs.
    if (isGalleryType) {
      const parentDir = parentDirOfPath(filePath);
      const twin = currentState.panes.find(p => p.type === meta.type
        && parentDirOfPath(p.path || '') === parentDir);
      if (twin) {
        setStore(prev => ({
          panes: prev.panes.map(p => p.id === twin.id ? { ...p, path: filePath } : p),
          activePaneId: twin.id,
          activeOpenFile: twin.id,
          editorFocusToken: prev.editorFocusToken + 1,
        }));
        void storeActions.refreshMediaGalleries(parentDir);
        return;
      }
    }

    // If the file is already open in a pane, switch directly to it
    const existing = currentState.panes.find(p => p.id === filePath);
    if (existing) {
      setStore(prev => ({
        activePaneId: filePath,
        activeOpenFile: filePath,
        editorFocusToken: prev.editorFocusToken + 1,
      }));
      return;
    }

    const name = isGalleryType ? galleryFolderLabel(filePath) : meta.name;
    let type: FilePaneType = meta.type;
    let language = meta.language;
    let content = '';
    let data: any = null;
    let isReadOnly = false;
    let isOfficeBinary = false;
    let officeSheetRender: SheetRenderMap | undefined;
    let officeDocTheme: DocDeckTheme | undefined;
    const isProtected = isPathProtected(filePath);

    // text-backed panes read their bytes; image/video galleries also gather
    // sibling media so the gallery surface can page across the folder.
    if (type === 'markdown' || type === 'code' || type === 'document' || type === 'spreadsheet') {
      const officeKind = type === 'document' ? 'document' : type === 'spreadsheet' ? 'spreadsheet' : null;
      // Binary OOXML/ODF office files are imported down to their text master
      // (mammoth / SheetJS) rather than read as raw bytes.
      if (officeKind && isBinaryOfficePath(filePath, officeKind)) {
        try {
          const { importDocumentRich, importOfficeBytes, importSpreadsheetMeta } = await import('./components/office/officeInterop');
          if (officeKind === 'document') {
            // Read the .docx's own fonts/colour once so the page paints like the
            // source; the editable master stays the plain HTML mammoth returns.
            const rich = await importDocumentRich(filePath);
            content = rich.html;
            officeDocTheme = rich.theme;
          } else {
            content = await importOfficeBytes(officeKind, filePath);
          }
          // Spreadsheets carry merges / column widths / anchored images that the
          // CSV master cannot hold; grab them once (best-effort) for rendering.
          if (officeKind === 'spreadsheet') {
            try { officeSheetRender = await importSpreadsheetMeta(filePath); } catch { /* view hints optional */ }
          }
          isOfficeBinary = true;
          if (isProtected) isReadOnly = true;
        } catch (e: any) {
          const msg = String(e?.message || e || '');
          if (msg.includes('PERMISSION_DENIED') || msg.includes('Permission denied') || msg.includes('EACCES')) {
            storeActions.openPasswordPrompt(filePath, undefined, 'file', currentState.sidebarVisible ? 'sidebar' : 'canvas');
            return;
          }
          console.warn('office import failed:', e);
          content = '';
        }
      } else {
        try {
          const raw = await bridge.readFile(filePath);
          // A text document on disk is a universal Word-HTML `.doc`; reduce it to
          // the editable body master (inverse of encodeOfficeText on save).
          content = officeKind ? decodeOfficeText(officeKind, raw) : raw;
          // Files outside home open as read-only by default; user can unlock via password prompt to edit
          if (isProtected) {
            isReadOnly = true;
          }
        } catch (e: any) {
          const msg = String(e?.message || e || '');
          if (msg.includes('PERMISSION_DENIED') || msg.includes('Permission denied') || msg.includes('EACCES')) {
            storeActions.openPasswordPrompt(filePath, undefined, 'file', currentState.sidebarVisible ? 'sidebar' : 'canvas');
            return;
          }
          console.warn(e);
        }
      }
    } else if (type === 'image-gallery' || type === 'video-gallery') {
      const dirPath = filePath.substring(0, filePath.lastIndexOf('/')) || '/';
      try {
        const items = await bridge.listDirectory(dirPath);
        const mediaFiles = buildGalleryItems(dirPath, type, items);
        data = mediaFiles.length > 0 ? mediaFiles : [{ name, path: filePath, type: 'file', size: 0 }];
      } catch (e: any) {
        const msg = String(e?.message || e || '');
        if (msg.includes('PERMISSION_DENIED') || msg.includes('Permission denied') || msg.includes('EACCES')) {
          storeActions.openPasswordPrompt(filePath, undefined, 'file', currentState.sidebarVisible ? 'sidebar' : 'canvas');
          return;
        }
        data = [{ name, path: filePath, type: 'file', size: 0 }];
      }
    }

    const newPane: FilePane = {
      id: filePath,
      name,
      path: filePath,
      type,
      content,
      language,
      data,
      isReadOnly,
      isUnsaved: false,
      savedContent: content,
      ...(officeKindOf(type) ? { officeMode: 'office' as const } : {}),
      ...(isOfficeBinary ? { officeBinary: true } : {}),
      ...(officeSheetRender ? { officeSheetRender } : {}),
      ...(officeDocTheme ? { officeDocTheme } : {}),
    };

    setStore(prev => ({
      panes: [...prev.panes, newPane],
      activePaneId: newPane.id,
      openFiles: prev.openFiles.includes(filePath) ? prev.openFiles : [...prev.openFiles, filePath],
      activeOpenFile: filePath,
      openFileContents: { ...prev.openFileContents, [filePath]: content },
      editorFocusToken: prev.editorFocusToken + 1,
    }));
  },

  // Legacy openFile
  openFile: (path: string, content: string) => {
    storeActions.openFileByPath(path);
  },

  closeFile: (path: string) => {
    storeActions.closePane(path);
  },

  // Filesystem Navigation (Matching CandyCode useFileSystem)
  navigateTo: (path: string) => {
    // Guard on the real current path, not the history tail: on startup resume
    // currentPath is persisted but navigationHistory resets to [home], so the
    // tail can equal a breadcrumb target while we're actually deeper (made the
    // $USER crumb a no-op until another crumb was clicked first).
    if (currentState.currentPath === path) return;
    const history = [...currentState.navigationHistory];
    const currentIndex = currentState.historyIndex;
    if (currentIndex < history.length - 1) {
      history.splice(currentIndex + 1);
    }
    if (history[history.length - 1] !== path) {
      history.push(path);
    }
    setStore({
      navigationHistory: history,
      historyIndex: history.length - 1,
      currentPath: path,
    });
    storeActions.refreshDirectory();
  },

  navigateBack: () => {
    if (currentState.historyIndex > 0) {
      const newIndex = currentState.historyIndex - 1;
      setStore({
        historyIndex: newIndex,
        currentPath: currentState.navigationHistory[newIndex],
      });
      storeActions.refreshDirectory();
    }
  },

  navigateForward: () => {
    if (currentState.historyIndex < currentState.navigationHistory.length - 1) {
      const newIndex = currentState.historyIndex + 1;
      setStore({
        historyIndex: newIndex,
        currentPath: currentState.navigationHistory[newIndex],
      });
      storeActions.refreshDirectory();
    }
  },

  navigateUp: () => {
    const current = currentState.currentPath;
    if (current === '/' || current === '') return;
    const parent = current.substring(0, current.lastIndexOf('/')) || '/';
    storeActions.navigateTo(parent);
  },

  goHome: () => {
    storeActions.navigateTo(getHomeDir());
  },

  toggleDotfiles: () => {
    const next = !currentState.showDotfiles;
    setStore({
      showDotfiles: next,
      ...(currentState.dialogShowHidden !== null ? { dialogShowHidden: next } : {}),
    });
    storeActions.refreshDirectory();
  },

  toggleProjectDotfiles: () => {
    const next = !currentState.showProjectDotfiles;
    setStore({
      showProjectDotfiles: next,
      ...(currentState.dialogShowHidden !== null ? { dialogShowHidden: next } : {}),
    });
  },

  refreshDirectory: async () => {
    try {
      const path = currentState.currentPath;
      const items = await bridge.listDirectory(path);
      const filtered = (currentState.showDotfiles
        ? items
        : items.filter(i => !i.name.startsWith('.'))
      ).filter(i => {
        if (path === '/var' && i.name === 'tmp') return false;
        return true;
      });
      const sorted: FileSystemItem[] = filtered.map(i => ({
        name: i.name,
        path: `${path.replace(/\/$/, '')}/${i.name}`,
        type: (i.isDir ? 'folder' : 'file') as 'file' | 'folder',
        size: i.size,
      })).sort((a, b) => {
        if (a.type === 'folder' && b.type === 'file') return -1;
        if (a.type === 'file' && b.type === 'folder') return 1;
        return a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' });
      });
      setStore({ directoryContent: sorted });
    } catch (e: any) {
      const msg = String(e?.message || e || '');
      if (msg.includes('PERMISSION_DENIED') || msg.includes('Permission denied') || msg.includes('EACCES')) {
        setStore({ directoryContent: [] });
        storeActions.openPasswordPrompt(currentState.currentPath, undefined, 'directory', 'sidebar');
        return;
      }
      console.warn('Failed to refresh directory:', e);
      setStore({ directoryContent: [] });
    }
  },

  getBreadcrumbs: (): Breadcrumb[] => {
    const path = currentState.currentPath;
    if (!path || path === '/') return [{ name: '/', path: '/' }];
    const parts = path.split('/').filter(Boolean);
    const breadcrumbs: Breadcrumb[] = [{ name: '/', path: '/' }];
    let accum = '';
    for (const part of parts) {
      accum += '/' + part;
      breadcrumbs.push({ name: part, path: accum });
    }
    return breadcrumbs;
  },

  // Context files & images for agent
  addContextFile: (file: { path: string; name: string }) => {
    setStore(prev => ({
      contextFiles: prev.contextFiles.some(f => f.path === file.path) ? prev.contextFiles : [...prev.contextFiles, file],
    }));
  },

  removeContextFile: (path: string) => {
    setStore(prev => ({
      contextFiles: prev.contextFiles.filter(f => f.path !== path),
    }));
  },

  addContextImage: (img: { path: string; data: string }) => {
    setStore(prev => ({
      contextImages: prev.contextImages.some(i => i.path === img.path) ? prev.contextImages : [...prev.contextImages, img],
    }));
  },

  removeContextImage: (path: string) => {
    setStore(prev => ({
      contextImages: prev.contextImages.filter(i => i.path !== path),
    }));
  },

  // Model management helpers
  addCustomModel: (model: ModelInfo) => {
    setStore(prev => ({
      customModels: [
        ...prev.customModels.filter(existing => existing.id !== model.id),
        model,
      ],
    }));
  },

  removeCustomModel: (id: string) => {
    setStore(prev => ({
      customModels: prev.customModels.filter(m => m.id !== id),
      activeModel: prev.activeModel === id ? PRESET_MODELS[0].id : prev.activeModel,
    }));
  },

  setOllamaStatus: (status: AppState['ollamaStatus']) => {
    setStore({ ollamaStatus: status });
  },

  refreshOllamaStatus: async () => {
    try {
      const res = await bridge.getOllamaStatus();
      setStore({ ollamaStatus: res });
      return res;
    } catch (e: any) {
      const fallback = { online: false, error: e?.message || 'Local runtime unreachable' };
      setStore({ ollamaStatus: fallback });
      return fallback;
    }
  },
};
