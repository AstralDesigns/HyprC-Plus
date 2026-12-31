import React, { useEffect, useRef, useState, useCallback } from 'react';
import ReactMarkdown from 'react-markdown';
import remarkGfm from 'remark-gfm';
import {
  Globe, FileText, Terminal, FileDiff, FileCode,
  ChevronDown, ChevronRight, ChevronUp, CheckCircle, Clock, Sparkles,
  Folder, Copy, Check, Edit2, RotateCcw,
  Brain, Zap, Eye, ListChecks,
  X, Lock, Code,
} from 'lucide-react';
import { useStore, getStore, Message, ToolCallData, storeActions, setStore, type PlanTask, type SuggestionsData, type SuggestionOption, type MessageBlock, type DiffData } from '../store';
import { bridge } from '../bridge';
import { FileIcon } from '../utils/fileIcons';
import { DiffWidget } from './DiffWidget';
import { CommandWidget } from './CommandWidget';
import { SelectionChip } from './SelectionChip';
import { selectionRangeLabel, type SelectionRef } from '../utils/editorClipboard';
import { agentEngine } from '../engine/agent-engine';
import { ImageLightboxModal } from './ImageLightboxModal';
import { PromptContextMenu } from './PromptContextMenu';
import { CodeBlock } from './CodeBlock';
import { diffLines, isDiffLang } from './DiffCode';

const MermaidDiagram = React.lazy(() => import('./MermaidDiagram').then(m => ({ default: m.MermaidDiagram })));
const DiffPreviewModal = React.lazy(() => import('./DiffPreviewModal').then(m => ({ default: m.DiffPreviewModal })));

/* ── Empty chat screen ──────────────────────────────────────────────── */
const EmptyChatScreen: React.FC = () => (
  <div className="chat-empty-stream animate-fade-in">
    <div className="chat-empty-icon-box">
      <Sparkles size={20} color="var(--accent-cyan)" />
    </div>
    <p className="chat-empty-title">Ready for instructions</p>
    <p className="chat-empty-hint">
      Ask a question, request code modifications, or attach files below.
    </p>
  </div>
);

/* ── Inline agentic phase indicator ────────────────────────────────── */
interface AgentPhase {
  kind: 'thinking' | 'searching' | 'reading' | 'writing' | 'running' | 'planning' | 'todo';
  label?: string;
}

const PHASE_META: Record<string, { icon: React.ReactNode; label: string; color: string }> = {
  thinking: { icon: <Brain size={12} />, label: 'Thinking…', color: 'var(--matugen-primary, #a0c9dc)' },
  searching: { icon: <Globe size={12} />, label: 'Searching the web…', color: 'var(--matugen-primary, #a0c9dc)' },
  reading:   { icon: <Eye size={12} />, label: 'Reading files…', color: 'var(--matugen-secondary, #b2cbd6)' },
  writing:   { icon: <FileDiff size={12} />, label: 'Writing file…', color: 'var(--matugen-primary, #a0c9dc)' },
  running:   { icon: <Terminal size={12} />, label: 'Running command…', color: 'var(--matugen-secondary, #b2cbd6)' },
  planning:  { icon: <Zap size={12} />, label: 'Planning…', color: 'var(--matugen-primary, #a0c9dc)' },
  todo:      { icon: <ListChecks size={12} />, label: 'Updating plan…', color: 'var(--matugen-secondary, #b2cbd6)' },
};

function deriveAgentPhase(tools?: ToolCallData[]): AgentPhase | null {
  if (!tools || tools.length === 0) return { kind: 'thinking' };
  const running = [...tools].reverse().find(t => t.status === 'running');
  if (!running) return null;
  if (running.name === 'web_search') return { kind: 'searching', label: `Searching: "${running.arguments?.query || ''}"` };
  if (running.name === 'read_file') return { kind: 'reading', label: `Reading ${running.arguments?.path?.split('/').pop() || ''}` };
  if (running.name === 'write_file') return { kind: 'writing', label: `Writing ${running.arguments?.path?.split('/').pop() || ''}` };
  if (running.name === 'list_directory') return { kind: 'reading', label: `Listing ${running.arguments?.path || ''}` };
  if (running.name === 'exec_command') return { kind: 'running', label: `$ ${running.arguments?.command || ''}` };
  if (running.name === 'run_command') return { kind: 'running', label: `$ ${running.arguments?.command || ''}` };
  if (['todo_add', 'todo_start', 'todo_done', 'todo_skip', 'todo_list'].includes(running.name)) {
    return { kind: 'todo', label: 'Updating plan…' };
  }
  if (running.name === 'task_complete') return { kind: 'planning', label: 'Completing task…' };
  return { kind: 'thinking' };
}

const AgentPhaseIndicator: React.FC<{ phase: AgentPhase; label?: string }> = ({ phase, label }) => {
  const meta = PHASE_META[phase.kind] || PHASE_META.thinking;
  const displayLabel = label || phase.label || meta.label;
  return (
    <div className="agent-phase-indicator animate-fade-in">
      <span className="agent-phase-dot" style={{ background: meta.color }} />
      <span style={{ color: meta.color }}>{meta.icon}</span>
      <span className="agent-phase-label" style={{ color: meta.color }}>{displayLabel}</span>
    </div>
  );
};

/* ── Elevated vs ambient tool classification ──────────────────────────
   Elevated tools (file writes, shell commands) always render as their own
   foreground card — never hidden inside the collapsed activity line.
   Everything else ("ambient" — reads, listings, search, plan bookkeeping)
   collapses into a single line that morphs to show the current step, and
   expands into a cascading timeline on click. */
const ELEVATED_TOOLS = ['write_file', 'exec_command', 'run_command'];

function isElevatedTool(name: string) {
  return ELEVATED_TOOLS.includes(name) || name === 'task_complete';
}

function isPrivilegeEscalationTool(tool: ToolCallData): boolean {
  if (!tool) return false;
  const cmd = String((tool.arguments as any)?.command || (tool.arguments as any)?.cmd || '');
  if (/\bsudo\b/.test(cmd) || (tool.arguments as any)?.sudo || (tool.arguments as any)?.elevated) {
    return true;
  }
  const status = tool.status;
  const error = String((tool as any).error || (typeof tool.result === 'string' ? tool.result : ''));
  if (status === 'error' && (
    error.includes('PERMISSION_DENIED') ||
    error.includes('Permission denied') ||
    error.includes('EACCES') ||
    error.includes('password') ||
    error.includes('sudo')
  )) {
    return true;
  }
  return false;
}

const AMBIENT_META: Record<string, { icon: React.ReactNode; label: (a: any) => string }> = {
  web_search:     { icon: <Globe size={12} />, label: a => `Searched: "${a?.query || a?.q || ''}"` },
  fetch_url:      { icon: <Globe size={12} />, label: a => `Fetched ${a?.url || ''}` },
  read_file:      { icon: <Eye size={12} />, label: a => `Read ${(a?.path || '').split('/').pop() || a?.path || ''}` },
  list_directory: { icon: <Folder size={12} />, label: a => `Listed ${a?.path || '.'}` },
  todo_add:       { icon: <ListChecks size={12} />, label: a => `Planned: ${a?.title || a?.task || ''}` },
  todo_start:     { icon: <ListChecks size={12} />, label: a => `Started: ${a?.title || ''}` },
  todo_done:      { icon: <ListChecks size={12} />, label: a => `Done: ${a?.title || ''}` },
  todo_skip:      { icon: <ListChecks size={12} />, label: a => `Skipped: ${a?.title || ''}` },
  todo_list:      { icon: <ListChecks size={12} />, label: () => 'Reviewed the plan' },
};

function ambientLabel(tool: ToolCallData): { icon: React.ReactNode; text: string } {
  const meta = AMBIENT_META[tool.name] || { icon: <Brain size={12} />, label: () => tool.name };
  return { icon: meta.icon, text: meta.label(tool.arguments) };
}

/* ── Interstitial narration: brief text between tool calls, rendered as a
   thin gradient separator rather than a full response bubble. Never the
   final answer of a turn — only text a model emits mid-loop ("Let me check
   the config first…"). Skippable by nature: if the model doesn't emit any,
   nothing renders here at all. Not expandable/interactive — the chevron is
   purely a "this wrapped to more than one line" hint, shown only when the
   text actually doesn't fit on one line at the panel's current width. */
const InterstitialLine: React.FC<{ text: string }> = ({ text }) => {
  const trimmed = text.trim();
  if (!trimmed) return null;
  return (
    <div className="agent-interstitial animate-fade-in">
      <span className="agent-interstitial-text">
        {trimmed}
      </span>
    </div>
  );
};

/* ── Live task checklist (§3.5) ─────────────────────────────────────────
   The Python agent loop's todo_add/start/done/skip/list tools all carry the
   authoritative plan snapshot in their tool_result `list` string (rendered by
   _TodoList.format()), e.g.:
       Todo (1/3 done):
         ✓ [1] Read the config
         ▶ [2] Edit the composer
         ☐ [3] Verify build
   We replay the latest such snapshot across the session's assistant turns and
   promote it to a live PlanTask[] checklist card instead of the old
   "Updating plan…" activity line alone. Reuses the existing PlanTask type. */
const TODO_TOOL_NAMES = ['todo_add', 'todo_start', 'todo_done', 'todo_skip', 'todo_list'];

function parseTodoList(text: string): PlanTask[] {
  const tasks: PlanTask[] = [];
  for (const rawLine of (text || '').split('\n')) {
    const line = rawLine.trim();
    // "✓ [2] Edit the composer (skipped: …)" — mark, [id], title
    const m = line.match(/^([✓▶○☐])\s*\[(\d+)\]\s*(.*)$/);
    if (!m) continue;
    const [, mark, id, rest] = m;
    const status: PlanTask['status'] =
      mark === '✓' ? 'completed' :
      mark === '▶' ? 'in_progress' :
      mark === '○' ? 'blocked' : 'pending';
    // Strip a trailing "(skipped: reason)" note into detail.
    let detail: string | undefined;
    let title = rest.trim();
    const skipNote = title.match(/\s*\(skipped:\s*(.*)\)$/i);
    if (skipNote) { detail = skipNote[1]; title = title.replace(skipNote[0], '').trim(); }
    tasks.push({ id, title, status, detail });
  }
  return tasks;
}

/** Most recent plan snapshot present in a session's messages, if any. */
function deriveLivePlan(messages: Message[]): PlanTask[] {
  let latest: PlanTask[] = [];
  for (const msg of messages) {
    if (msg.role !== 'assistant') continue;
    for (const tool of msg.tools || []) {
      if (!TODO_TOOL_NAMES.includes(tool.name) || tool.status !== 'completed') continue;
      const list = (tool.result as any)?.list;
      if (typeof list === 'string' && list.includes('[')) {
        const parsed = parseTodoList(list);
        if (parsed.length > 0) latest = parsed;
      }
    }
  }
  return latest;
}

const PlanChecklistCard: React.FC<{ tasks: PlanTask[]; running: boolean }> = ({ tasks, running }) => {
  const [collapsed, setCollapsed] = useState(false);
  const done = tasks.filter(t => t.status === 'completed').length;
  const allDone = done === tasks.length && tasks.length > 0;
  const boxColor = (s: PlanTask['status']) =>
    s === 'completed' ? '#22c55e' : s === 'in_progress' ? 'var(--matugen-primary, #a0c9dc)' : s === 'blocked' ? 'var(--matugen-error, #ffb4ab)' : 'var(--text-muted)';
  return (
    <div className="plan-checklist-card animate-fade-in">
      <div className="plan-checklist-header" onClick={() => setCollapsed(c => !c)}>
        {collapsed ? <ChevronRight size={13} /> : <ChevronDown size={13} />}
        <ListChecks size={13} color={allDone ? '#22c55e' : 'var(--matugen-primary, #a0c9dc)'} />
        <span className="plan-checklist-title">Quest plan</span>
        <span className="plan-checklist-count">{done}/{tasks.length}</span>
        {running && !allDone && <Clock size={11} className="agent-activity-spin" />}
      </div>
      {!collapsed && (
        <div className="plan-checklist-body">
          {tasks.map(t => (
            <label key={t.id} className={`plan-checklist-row status-${t.status}`} title={t.detail}>
              <span className="plan-checklist-box" style={{ borderColor: boxColor(t.status), color: boxColor(t.status) }}>
                {t.status === 'completed' ? <Check size={11} />
                  : t.status === 'in_progress' ? <Zap size={10} />
                  : t.status === 'blocked' ? <X size={10} /> : null}
              </span>
              <span className="plan-checklist-text">{t.title}</span>
            </label>
          ))}
        </div>
      )}
    </div>
  );
};

/* ── Agent activity: single morphing line ↔ cascading timeline ────────── */
const AgentActivity: React.FC<{ tools: ToolCallData[]; running: boolean }> = ({ tools, running }) => {
  const [expanded, setExpanded] = useState(false);
  const ambient = tools.filter(t => !isElevatedTool(t.name));
  if (ambient.length === 0) return null;

  const activeStep = running ? [...ambient].reverse().find(t => t.status === 'running') : null;
  const lastStep = ambient[ambient.length - 1];
  const headerStep = activeStep || lastStep;
  const { icon, text } = ambientLabel(headerStep);
  const isLive = !!activeStep;

  return (
    <div className={`agent-activity ${expanded ? 'agent-activity-expanded' : ''}`}>
      <div className="agent-activity-line" onClick={() => setExpanded(!expanded)}>
        {expanded ? <ChevronDown size={12} /> : <ChevronRight size={12} />}
        <span className={`agent-activity-icon ${isLive ? 'agent-activity-icon-live' : ''}`}>{icon}</span>
        <span className="agent-activity-label">{text}</span>
        <span className="agent-activity-count">{ambient.length} step{ambient.length === 1 ? '' : 's'}</span>
      </div>

      {expanded && (
        <div className="agent-activity-cascade">
          {ambient.map(tool => {
            const row = ambientLabel(tool);
            return (
              <div key={tool.id} className="agent-activity-row">
                <span className={`agent-activity-row-icon status-${tool.status}`}>{row.icon}</span>
                <span className="agent-activity-row-label">{row.text}</span>
                {tool.status === 'running'
                  ? <Clock size={11} className="agent-activity-spin" />
                  : tool.status === 'error'
                  ? <X size={11} color="var(--matugen-error, #ef4444)" />
                  : <CheckCircle size={11} color="#22c55e" />}
              </div>
            );
          })}
        </div>
      )}
    </div>
  );
};

function resolveMentionPath(rawPath: string): { fullPath: string; displayName: string; confident: boolean } {
  let clean = rawPath.trim().replace(/^file:\/\//, "");
  const home = (window as any).__hyprcandyHome || "/home/king";
  if (clean.startsWith("~/")) {
    clean = home + clean.slice(1);
  } else if (clean === "~") {
    clean = home;
  }

  const fileName = clean.split("/").pop() || clean;

  // Already absolute — high confidence (agent explicitly wrote the full path)
  if (clean.startsWith("/")) {
    return { fullPath: clean, displayName: fileName, confident: true };
  }

  // Check known modified diff paths in store to match partial mentions like 'candylock/shell.qml'
  try {
    const st = getStore();
    const allDiffs: string[] = [];
    st.sessions.forEach(s => {
      s.messages.forEach(m => {
        (m.diffs || []).forEach(d => {
          if (d.filePath) allDiffs.push(d.filePath);
        });
      });
    });
    const matched = allDiffs.find(p => p.endsWith('/' + clean) || p.endsWith(clean));
    if (matched) {
      return { fullPath: matched, displayName: fileName, confident: true };
    }

    // Also check tool call arguments (read_file, write_file, etc.) across the current session
    const session = st.sessions.find(s => s.id === st.activeSessionId);
    if (session) {
      for (const msg of session.messages) {
        for (const tool of ((msg as any).tools || [])) {
          const toolPath: string = (tool.arguments as any)?.path || '';
          if (toolPath && (toolPath.endsWith('/' + clean) || toolPath.endsWith(clean) || toolPath.includes(clean))) {
            return { fullPath: toolPath, displayName: fileName, confident: true };
          }
        }
      }
    }
  } catch {}

  // Try known project root prefixes — only confident when subdir pattern matches
  const home2 = (window as any).__hyprcandyHome || "/home/king";
  const knownPrefixes = [
    `${home2}/.HyprC-Plus/`,
    `${home2}/.hyprcandy/`,
    `/mnt/`,
  ];
  for (const prefix of knownPrefixes) {
    const candidate = prefix + clean;
    if (clean.includes('.config/') || clean.includes('.local/') || clean.includes('lockscreens/') || clean.includes('quickshell/')) {
      return { fullPath: candidate, displayName: fileName, confident: true };
    }
  }

  // Generic fallback — not confident; caller can render as plain text instead
  return { fullPath: home + (clean.startsWith('.') ? '/' + clean : '/.hyprcandy/' + clean), displayName: fileName, confident: false };
}

function isExplicitFile(text: string): boolean {
  if (!text) return false;
  const clean = text.trim();
  if (clean.endsWith('/') || clean.endsWith('\\')) return false;

  const fileName = clean.split('/').pop() || '';
  if (!fileName) return false;

  if (fileName === '.' || fileName === '..') return false;
  if (fileName.startsWith('.') && !fileName.slice(1).includes('.')) return false;

  const knownFiles = new Set(['dockerfile', 'makefile', 'gemfile', 'procfile', 'licence', 'license', 'readme']);
  if (knownFiles.has(fileName.toLowerCase())) return true;

  return /\.[a-zA-Z0-9_-]{1,8}$/.test(fileName);
}

const renderMarkdown = (content: string, summaryMode?: boolean | string, selectionRefs?: SelectionRef[]) => {
  // summaryMode can be true (summary code style) or a legacy string (extra CSS class)
  const isSummary = summaryMode === true;
  const extraClass = typeof summaryMode === 'string' ? summaryMode : '';
  let processed = content;
  if (selectionRefs && selectionRefs.length > 0) {
    let refIdx = 0;
    processed = content.replace(/⟦([^⟧]+)⟧/g, (match, p1) => {
      const trimmed = p1.trim();
      const foundIdx = selectionRefs.findIndex((r) => {
        const label = `${r.name} ${selectionRangeLabel(r)}`;
        return label === trimmed || trimmed.includes(r.name);
      });
      const useIdx = foundIdx !== -1 ? foundIdx : refIdx;
      refIdx++;
      return `[${trimmed}](selection://${useIdx})`;
    });
  }

  return (
    <div className="markdown-body">
      <ReactMarkdown
        remarkPlugins={[remarkGfm]}
        components={{
          ...(isSummary ? {
            // In summary mode, fenced blocks with a real language render through
            // the themed read-only Monaco CodeBlock (mirrors the canvas markdown
            // preview). mermaid + diff keep their dedicated code-child renderers,
            // so we only intercept here when the language is neither.
            pre({ node, children, ...props }: any) {
              const codeEl = (node?.children || []).find((c: any) => c.tagName === 'code');
              let lang = '';
              if (codeEl) {
                const cls: string = (codeEl.properties?.className || []).join(' ');
                lang = (cls.match(/language-([\w-]+)/) || [])[1] || '';
              }
              if (lang && lang !== 'mermaid' && !isDiffLang(lang)) {
                let text = '';
                const walk = (n: any) => {
                  if (n.type === 'text') { text += n.value; return; }
                  (n.children || []).forEach(walk);
                };
                walk(codeEl);
                return <CodeBlock code={text.replace(/\n$/, '')} lang={lang} />;
              }
              return (
                <pre data-lang={lang || undefined} {...props}>
                  {children}
                </pre>
              );
            },
          } : {}),
          a({ node, href, children, ...props }: any) {
            if (href && href.startsWith('selection://')) {
              const idx = parseInt(href.replace('selection://', ''), 10);
              const ref = selectionRefs?.[idx];
              if (ref) {
                return (
                  <SelectionChip
                    sel={ref}
                    className="selection-chip-inline"
                    onClick={(e) => {
                      e.preventDefault();
                      e.stopPropagation();
                      storeActions.openFileByPath(ref.path);
                    }}
                  />
                );
              }
            }
            const cleanPath = (href || '').replace(/^file:\/\//, '');
            if (cleanPath && isExplicitFile(cleanPath)) {
              const { fullPath, displayName, confident } = resolveMentionPath(cleanPath);
              if (confident) {
                return (
                  <a
                    href={href}
                    className="interactive-file-mention"
                    onClick={(e) => {
                      e.preventDefault();
                      e.stopPropagation();
                      storeActions.openFileByPath(fullPath);
                    }}
                    title={`Open ${fullPath}`}
                    {...props}
                  >
                    <FileIcon name={displayName} size={11} />
                    <span>{displayName}</span>
                  </a>
                );
              }
              // Not confident — render as a plain styled link (non-interactive chip)
              return (
                <a href={href} target="_blank" rel="noreferrer" {...props}>
                  {children}
                </a>
              );
            }
            return (
              <a href={href} target="_blank" rel="noreferrer" {...props}>
                {children}
              </a>
            );
          },
          code({ node, className, children, ...props }: any) {
            const match = /language-(\w+)/.exec(className || '');
            const lang = match ? match[1] : '';

            if (lang === 'mermaid') {
              return (
                <React.Suspense fallback={null}>
                  <MermaidDiagram code={String(children).replace(/\n$/, '')} />
                </React.Suspense>
              );
            }

            // Standard diff coloring, shared with the canvas markdown preview.
            if (isDiffLang(lang)) {
              const lines = diffLines(String(children));
              return isSummary
                ? <code className="md-diff">{lines}</code>
                : <pre className="md-diff-pre"><code className="md-diff">{lines}</code></pre>;
            }

            const isInline = !className;
            if (isInline) {
              const text = String(children || '').trim();
              if (!text.includes('\n') && !text.includes(' ') && isExplicitFile(text)) {
                const { fullPath, displayName, confident } = resolveMentionPath(text);
                if (confident) {
                  return (
                    <code
                      className="interactive-file-mention"
                      onClick={(e) => {
                        e.preventDefault();
                        e.stopPropagation();
                        storeActions.openFileByPath(fullPath);
                      }}
                      title={`Open ${fullPath}`}
                      {...props}
                    >
                      <FileIcon name={displayName} size={11} />
                      <span>{displayName}</span>
                    </code>
                  );
                }
                // Not confident — plain inline code, no chip
                return <code {...props}>{children}</code>;
              }
              return <code {...props}>{children}</code>;
            }
            // Summary mode supplies its own themed <pre> wrapper (data-lang
            // label); emitting another here would nest pre-in-pre.
            if (isSummary) {
              return <code className={className} {...props}>{children}</code>;
            }
            return (
              <pre>
                <code className={className} {...props}>{children}</code>
              </pre>
            );
          }
        }}
      >
        {processed}
      </ReactMarkdown>
    </div>
  );
};

const TaskCompleteWidget: React.FC<{
  summary: string;
  remaining?: string;
  suggestions?: string[];
  screenshots?: Array<{ path: string; caption?: string } | string>;
  onOpenImage?: (src: string) => void;
}> = ({ summary, remaining, suggestions, screenshots, onOpenImage }) => {
  const handleSuggestionClick = (suggestion: string) => {
    window.dispatchEvent(new CustomEvent('composer_set_text', { detail: suggestion }));
  };

  return (
    <div style={{
      margin: '6px 0',
      padding: '0',
    }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: '6px', color: 'var(--matugen-primary, #a0c9dc)', fontSize: '11px', fontWeight: 600, marginBottom: '6px' }}>
        <CheckCircle size={13} color="#22c55e" /> Task complete
      </div>
      <div className="markdown-body task-complete-summary" style={{ color: 'var(--text-primary)', fontSize: '12px' }}>
        {renderMarkdown(summary, true)}
      </div>
      {remaining ? <div style={{ marginTop: '5px', color: 'var(--text-muted)', fontSize: '10px' }}>Remaining: {remaining}</div> : null}

      {/* Verification screenshots */}
      {screenshots && screenshots.length > 0 && (
        <div className="task-verification-list">
          {screenshots.map((s, idx) => {
            const p = typeof s === 'string' ? s : s.path;
            const caption = typeof s === 'object' ? s.caption : undefined;
            const src = p.startsWith('file://') ? p : `file://${p}`;
            return (
              <div key={idx} className="task-verification-card">
                <button
                  type="button"
                  className="task-verification-thumb"
                  onClick={() => onOpenImage?.(src)}
                  title="Click to view verification screenshot in lightbox"
                >
                  <img src={src} alt={caption || 'Verification screenshot'} />
                </button>
                {caption && <div className="task-verification-caption">{caption}</div>}
              </div>
            );
          })}
        </div>
      )}

      {suggestions && suggestions.length > 0 && (
        <div className="task-suggestions-section">
          <div className="task-suggestions-label">
            <Sparkles size={11} color="var(--matugen-primary, #a0c9dc)" />
            <span>Suggested next steps</span>
          </div>
          <div className="task-suggestions-chips">
            {suggestions.map((sug, i) => (
              <button
                key={i}
                type="button"
                className="task-suggestion-chip"
                onClick={() => handleSuggestionClick(sug)}
                title="Click to populate chat input for review & editing"
              >
                <Sparkles size={10} style={{ opacity: 0.8 }} />
                <span>{sug}</span>
              </button>
            ))}
          </div>
        </div>
      )}
    </div>
  );
};

/* ── Persistent Files Changed Widget ───────────────────────────────── */
const FilesChangedWidget: React.FC<{
  diffs: DiffData[];
}> = ({ diffs }) => {
  const [expanded, setExpanded] = useState(false);
  const [showPreviewModal, setShowPreviewModal] = useState(false);
  if (!diffs || diffs.length === 0) return null;

  const totalAdd = diffs.reduce((n, d) => n + (d.additions || 0), 0);
  const totalDel = diffs.reduce((n, d) => n + (d.deletions || 0), 0);

  return (
    <>
      <div className="files-changed-widget">
        <div
          className="files-changed-header"
          onClick={() => setExpanded(e => !e)}
          data-tip="Click to toggle changed files list"
        >
          <div className="files-changed-title">
            {expanded ? <ChevronDown size={12} /> : <ChevronRight size={12} />}
            <FileCode size={12} color="var(--matugen-primary, #a0c9dc)" />
            <strong>{diffs.length} file{diffs.length === 1 ? '' : 's'} changed</strong>
            {totalAdd > 0 && <span className="stat-add">+{totalAdd}</span>}
            {totalDel > 0 && <span className="stat-del">-{totalDel}</span>}
          </div>
          <div className="files-changed-actions" onClick={e => e.stopPropagation()}>
            <button
              type="button"
              className="files-changed-preview-btn"
              onClick={() => setShowPreviewModal(true)}
              title="Preview all changes in diff modal"
            >
              <Eye size={11} /> Preview
            </button>
          </div>
        </div>
        {expanded && (
          <div className="files-changed-list">
            {diffs.map(d => {
              const parts = d.filePath.split('/');
              const fileName = parts.pop() || d.filePath;
              const dirPath = parts.slice(-2).join('/');
              return (
                <div
                  key={d.filePath}
                  className="files-changed-row"
                  onClick={() => storeActions.openFileByPath(d.filePath)}
                  title={`Open ${d.filePath} in canvas`}
                >
                  <FileIcon name={fileName} isDir={false} size={13} />
                  <span className="files-changed-name">{fileName}</span>
                  {dirPath && <span className="files-changed-dir">…/{dirPath}</span>}
                  <span className="files-changed-spacer" />
                  {d.additions != null && d.additions > 0 && (
                    <span className="stat-add">+{d.additions}</span>
                  )}
                  {d.deletions != null && d.deletions > 0 && (
                    <span className="stat-del">-{d.deletions}</span>
                  )}
                </div>
              );
            })}
          </div>
        )}
      </div>

      {showPreviewModal && (
        <React.Suspense fallback={null}>
          <DiffPreviewModal
            diffs={diffs}
            onClose={() => setShowPreviewModal(false)}
          />
        </React.Suspense>
      )}
    </>
  );
};

/* ── Main stream ────────────────────────────────────────────────────── */
/* ── Visible reasoning: collapsible, dimmed chain-of-thought ─────── */
const ReasoningSection: React.FC<{ content: string; live: boolean }> = ({ content, live }) => {
  const [expanded, setExpanded] = useState(false);
  return (
    <div className={`reasoning-section ${expanded ? 'reasoning-expanded' : ''}`}>
      <div className="reasoning-header" onClick={() => setExpanded(e => !e)}>
        {expanded ? <ChevronDown size={12} /> : <ChevronRight size={12} />}
        <Brain size={12} />
        <span className="reasoning-title">Thinking</span>
        {live && <Clock size={11} className="agent-activity-spin" />}
      </div>
      {expanded && <div className="reasoning-body">{content}</div>}
    </div>
  );
};

/* ── Steering marker: an instruction the user injected mid-run ─────── */
const SteerMarker: React.FC<{ content: string }> = ({ content }) => (
  <div className="steer-marker animate-fade-in">
    <Zap size={10} style={{ opacity: 0.8, flexShrink: 0 }} />
    <span className="steer-marker-text">{content}</span>
  </div>
);

/* Routes a finished answer string back to the agent: steer the running turn when
   one is active (or forced), otherwise start a fresh turn via the composer's
   agent_user_prompt path. Shared by single chips and the multi-question form. */
const sendSuggestionText = (text: string, forceSteer = false) => {
  const t = (text || '').trim();
  if (!t) return;
  setStore({ activeSuggestions: null });
  const running = getStore().agentRunning;
  if (forceSteer || running) {
    void agentEngine.steer(t).then((ok) => {
      if (!ok) window.dispatchEvent(new CustomEvent('agent_user_prompt', { detail: t }));
    });
  } else {
    window.dispatchEvent(new CustomEvent('agent_user_prompt', { detail: t }));
  }
};

const dispatchSuggestion = (opt: SuggestionOption) => {
  sendSuggestionText((opt.promptText || opt.label || '').trim(), opt.sendAs === 'steer');
};

/* ── Multi-question clarification form (Qoder-style) ────────────────
   Each question renders its choices as buttons plus a trailing free-text
   "Other" field (the last choice). The user answers every question, then one
   Submit composes all answers into a single follow-up message. */
const ClarifyQuestions: React.FC<{ data: SuggestionsData }> = ({ data }) => {
  const questions = data.questions || [];
  const [picks, setPicks] = useState<(number | null)[]>(() => questions.map(() => null));
  const [customs, setCustoms] = useState<string[]>(() => questions.map(() => ''));
  const [submitted, setSubmitted] = useState(false);

  const answerFor = (qi: number): string => {
    const q = questions[qi];
    const ci = picks[qi];
    if (ci != null && q.options[ci]) return (q.options[ci].promptText || q.options[ci].label || '').trim();
    if (q.allowCustom !== false && customs[qi].trim()) return customs[qi].trim();
    return '';
  };
  const allAnswered = questions.length > 0 && questions.every((_, qi) => answerFor(qi).length > 0);

  const choose = (qi: number, oi: number) => {
    if (submitted) return;
    setPicks(prev => prev.map((v, i) => (i === qi ? oi : v)));
    setCustoms(prev => prev.map((v, i) => (i === qi ? '' : v)));
  };
  const typeCustom = (qi: number, val: string) => {
    if (submitted) return;
    setCustoms(prev => prev.map((v, i) => (i === qi ? val : v)));
    if (val.trim()) setPicks(prev => prev.map((v, i) => (i === qi ? null : v)));
  };
  const submit = () => {
    if (submitted || !allAnswered) return;
    const composed = questions.map((q, qi) => `${q.question}\n→ ${answerFor(qi)}`).join('\n\n');
    setSubmitted(true);
    sendSuggestionText(composed);
  };

  return (
    <div className={`clarify-form animate-fade-in${submitted ? ' clarify-form-done' : ''}`}>
      {data.question ? <div className="clarify-intro">{data.question}</div> : null}
      {questions.map((q, qi) => (
        <div className="clarify-question" key={qi}>
          <div className="clarify-question-text">{q.question}</div>
          <div className="clarify-options">
            {q.options.map((opt, oi) => (
              <button
                key={`${opt.label}-${oi}`}
                type="button"
                className={`clarify-option${picks[qi] === oi ? ' clarify-option-selected' : ''}`}
                onClick={() => choose(qi, oi)}
                disabled={submitted}
              >
                {opt.label}
              </button>
            ))}
            {q.allowCustom !== false && (
              <input
                type="text"
                className={`clarify-custom${customs[qi].trim() ? ' clarify-custom-active' : ''}`}
                placeholder="Other — type your own answer…"
                value={customs[qi]}
                disabled={submitted}
                onChange={e => typeCustom(qi, e.target.value)}
              />
            )}
          </div>
        </div>
      ))}
      <div className="clarify-footer">
        <button type="button" className="clarify-submit" onClick={submit} disabled={submitted || !allAnswered}>
          {submitted ? 'Sent' : 'Submit answers'}
        </button>
      </div>
    </div>
  );
};

/* ── Suggestion chips (clarify / next-step) ──────────────────── */
const SuggestionChips: React.FC<{ data: SuggestionsData }> = ({ data }) => {
  if (data.questions && data.questions.length) return <ClarifyQuestions data={data} />;
  return (
    <div className="suggestion-block animate-fade-in">
      {data.question ? <div className="suggestion-question">{data.question}</div> : null}
      <div className="suggestion-chips">
        {data.options.map((opt, idx) => (
          <button
            key={`${opt.label}-${idx}`}
            type="button"
            className="suggestion-chip"
            onClick={() => dispatchSuggestion(opt)}
          >
            {opt.label}
          </button>
        ))}
      </div>
    </div>
  );
};

/* ── Spec-driven plan card (§3.4): markdown + Approve/Revise/Cancel gate ── */
const SpecCard: React.FC<{ markdown: string; status: 'drafting' | 'ready'; actionable: boolean }> = ({ markdown, status, actionable }) => {
  const [revising, setRevising] = useState(false);
  const [reviseText, setReviseText] = useState('');
  const [busy, setBusy] = useState(false);
  const act = (fn: () => Promise<boolean>) => { setBusy(true); void fn().finally(() => setBusy(false)); };
  return (
    <div className="spec-card animate-fade-in">
      <div className="spec-card-header">
        <ListChecks size={14} />
        <span className="spec-card-title">Implementation plan</span>
        {status === 'drafting' && <span className="spec-card-badge">drafting…</span>}
      </div>
      <div className="spec-card-body">
        {status === 'drafting'
          ? <div className="spec-card-drafting">Drafting a plan for your review…</div>
          : <div className="markdown-body"><ReactMarkdown>{markdown}</ReactMarkdown></div>}
      </div>
      {actionable && status === 'ready' && (
        <div className="spec-card-actions">
          {revising ? (
            <div className="spec-revise">
              <textarea
                className="spec-revise-input"
                value={reviseText}
                onChange={e => setReviseText(e.target.value)}
                placeholder="What should change about this plan?"
                rows={2}
              />
              <div className="spec-revise-btns">
                <button className="spec-btn spec-btn-ghost" onClick={() => setRevising(false)} disabled={busy}>Back</button>
                <button className="spec-btn" onClick={() => act(() => agentEngine.approve('revise', reviseText).then(() => { setReviseText(''); setRevising(false); return true; }))} disabled={busy || !reviseText.trim()}>Send revision</button>
              </div>
            </div>
          ) : (
            <>
              <button className="spec-btn spec-btn-primary" onClick={() => act(() => agentEngine.approve('approve'))} disabled={busy}><CheckCircle size={13} /> Build</button>
              <button className="spec-btn" onClick={() => setRevising(true)} disabled={busy}><Edit2 size={12} /> Edit</button>
              <button className="spec-btn spec-btn-ghost" onClick={() => act(() => agentEngine.approve('cancel'))} disabled={busy}><X size={12} /> Cancel</button>
            </>
          )}
        </div>
      )}
    </div>
  );
};

/* ── Verification gate card (§3.8): build/test result with log ─────── */
const VerificationCard: React.FC<{ command: string; status: 'running' | 'complete'; exitCode?: number; output?: string; passed?: boolean }> = ({ command, exitCode, output, passed }) => {
  const [open, setOpen] = useState(false);
  return (
    <div className={`verification-card animate-fade-in ${passed === true ? 'status-passed' : passed === false ? 'status-failed' : 'status-running'}`}>
      <div className="verification-header" onClick={() => output && setOpen(o => !o)}>
        {passed === true
          ? <CheckCircle size={13} color="#22c55e" />
          : passed === false
          ? <X size={13} color="var(--matugen-error, #ef4444)" />
          : <Clock size={13} className="agent-activity-spin" />}
        <Terminal size={12} />
        <code className="verification-cmd">{command}</code>
        <span className="verification-status">
          {passed === true ? 'passed' : passed === false ? `failed · exit ${exitCode}` : 'running…'}
        </span>
        {output ? <span className="verification-toggle">{open ? <ChevronDown size={12} /> : <ChevronRight size={12} />}</span> : null}
      </div>
      {open && output && <pre className="verification-output">{output}</pre>}
    </div>
  );
};

export const ChatStream: React.FC = () => {
  const [store] = useStore();
  const bottomRef = useRef<HTMLDivElement>(null);
  const containerRef = useRef<HTMLDivElement>(null);
  const [showJumpToBottom, setShowJumpToBottom] = useState(false);

  const activeSession = store.sessions.find(s => s.id === store.activeSessionId);
  const messages = activeSession?.messages || [];

  const prevMsgCountRef = useRef(messages.length);
  useEffect(() => {
    if (!store.chatVisible) return;
    const node = containerRef.current || bottomRef.current?.parentElement;
    if (!node) return;
    const isNewMessage = messages.length > prevMsgCountRef.current;
    prevMsgCountRef.current = messages.length;
    const nearBottom = node.scrollHeight - node.scrollTop - node.clientHeight < 160;
    if (isNewMessage || nearBottom) {
      // Immediate scroll followed by animation frames to ensure newly added bubble is fully in view above composer
      node.scrollTo({ top: node.scrollHeight, behavior: isNewMessage ? 'auto' : 'smooth' });
      if (isNewMessage) {
        requestAnimationFrame(() => {
          node.scrollTo({ top: node.scrollHeight, behavior: 'smooth' });
        });
      }
    }
  }, [messages, store.agentRunning, store.chatVisible]);

  useEffect(() => {
    const node = containerRef.current;
    if (!node) return;
    // Smooth-scroll animations (the auto-scroll-to-bottom effect above)
    // fire a 'scroll' event on essentially every animation frame — rAF-
    // throttle so this doesn't add a re-render per frame on top of that.
    let rafId: number | null = null;
    const onScroll = () => {
      if (rafId !== null) return;
      rafId = requestAnimationFrame(() => {
        rafId = null;
        const nearBottom = node.scrollHeight - node.scrollTop - node.clientHeight < 160;
        setShowJumpToBottom(prev => (prev === !nearBottom ? prev : !nearBottom));
      });
    };
    onScroll();
    node.addEventListener('scroll', onScroll, { passive: true });
    return () => {
      node.removeEventListener('scroll', onScroll);
      if (rafId !== null) cancelAnimationFrame(rafId);
    };
  }, [activeSession?.id]);

  // On session switch / resume — including the initial load of the last active
  // chat when the workspace starts — jump to the end so the panel focuses where
  // the conversation ended. The incremental follow effect above only scrolls
  // when already near the bottom, so a freshly-mounted list would otherwise
  // stay pinned to the top. The rAF + short settle re-scroll covers late
  // markdown/image/diff layout that grows scrollHeight after the first commit.
  useEffect(() => {
    if (!store.chatVisible) return;
    const node = containerRef.current || bottomRef.current?.parentElement;
    if (!node) return;
    const jump = () => node.scrollTo({ top: node.scrollHeight, behavior: 'auto' });
    jump();
    const raf = requestAnimationFrame(jump);
    const settle = setTimeout(jump, 120);
    return () => { cancelAnimationFrame(raf); clearTimeout(settle); };
  }, [activeSession?.id, store.chatVisible]);

  const [streamMenu, setStreamMenu] = useState<{ x: number; y: number; el: HTMLElement | null } | null>(null);

  const jumpToBottom = () => {
    const node = containerRef.current || bottomRef.current?.parentElement;
    if (node) {
      node.scrollTo({ top: node.scrollHeight, behavior: 'smooth' });
    }
  };

  useEffect(() => {
    const onScrollBottom = () => {
      const node = containerRef.current || bottomRef.current?.parentElement;
      if (node) {
        node.scrollTo({ top: node.scrollHeight, behavior: 'smooth' });
      }
      requestAnimationFrame(() => {
        if (node) node.scrollTo({ top: node.scrollHeight, behavior: 'smooth' });
      });
      setTimeout(() => {
        if (node) node.scrollTo({ top: node.scrollHeight, behavior: 'smooth' });
      }, 60);
      setTimeout(() => {
        if (node) node.scrollTo({ top: node.scrollHeight, behavior: 'smooth' });
      }, 180);
      // Extra settle after DOM has fully painted new user bubble
      setTimeout(() => {
        if (node) node.scrollTo({ top: node.scrollHeight, behavior: 'smooth' });
      }, 350);
    };
    window.addEventListener('chat_scroll_to_bottom', onScrollBottom);
    return () => window.removeEventListener('chat_scroll_to_bottom', onScrollBottom);
  }, []);

  if (messages.length === 0) {
    return <EmptyChatScreen />;
  }

  // Live phase from the last assistant message
  const lastMsg = messages[messages.length - 1];
  const currentPhase = store.agentRunning ? deriveAgentPhase(lastMsg?.tools) : null;

  return (
    <>
      {showJumpToBottom && (
        <button type="button" className="chat-scroll-to-bottom-btn" onClick={jumpToBottom} title="Jump to latest">
          <ChevronDown size={15} />
        </button>
      )}
      <div
        ref={containerRef}
        className="chat-stream"
        onContextMenu={(e) => {
          e.preventDefault();
          e.stopPropagation();
          const target = (e.target as HTMLElement)?.closest?.('.message-assistant, .agent-turn, .thought-content, .chat-stream') as HTMLElement | null;
          setStreamMenu({ x: e.clientX, y: e.clientY, el: target || containerRef.current });
        }}
        style={{
        flex: 1, minHeight: 0, overflowY: 'auto', padding: '16px 14px',
        display: 'flex', flexDirection: 'column', gap: '4px',
      }}>
        {messages.map((msg, idx) => (
        <MessageBlock
          key={msg.id || idx}
          sessionId={store.activeSessionId}
          message={msg}
          isLast={idx === messages.length - 1}
          agentRunning={store.agentRunning}
          previousMessages={messages.slice(0, idx)}
        />
      ))}

      {/* Live phase pill shown only when the last message is from user (before assistant turn is mounted) */}
      {store.agentRunning && currentPhase && lastMsg?.role === 'user' && (
        <div className="agent-phase-standalone animate-fade-in" style={{ marginTop: '4px', paddingLeft: '12px' }}>
          <AgentPhaseIndicator phase={currentPhase} />
        </div>
      )}
      <div ref={bottomRef} style={{ height: '16px', flexShrink: 0 }} />
      </div>
      {streamMenu && (
        <PromptContextMenu
          x={streamMenu.x}
          y={streamMenu.y}
          targetEl={streamMenu.el}
          readOnly
          onClose={() => setStreamMenu(null)}
        />
      )}
    </>
  );
};

/* ── Message block ──────────────────────────────────────────────────── */
const MessageBlock: React.FC<{
  sessionId: string;
  message: Message;
  isLast: boolean;
  agentRunning: boolean;
  previousMessages: Message[];
}> = ({ sessionId, message, isLast, agentRunning, previousMessages }) => {
  if (message.role === 'user') {
    return (
      <UserBubble
        sessionId={sessionId}
        message={message}
        agentRunning={agentRunning}
        previousMessages={previousMessages}
      />
    );
  }

  return (
    <AgentTurn
      sessionId={sessionId}
      message={message}
      isLast={isLast}
      agentRunning={agentRunning}
      previousMessages={previousMessages}
    />
  );
};

/* ── User bubble ────────────────────────────────────────────────────── */
const UserBubble: React.FC<{
  sessionId: string;
  message: Message;
  agentRunning: boolean;
  previousMessages: Message[];
}> = ({ sessionId, message, agentRunning, previousMessages }) => {
  const [isEditing, setIsEditing] = useState(false);
  const [editValue, setEditValue] = useState(message.content);
  const [copied, setCopied] = useState(false);
  const [contextMenuPos, setContextMenuPos] = useState<{ x: number; y: number } | null>(null);
  const [activeLightbox, setActiveLightbox] = useState<string | null>(null);
  const textareaRef = useRef<HTMLTextAreaElement>(null);
  const editContainerRef = useRef<HTMLDivElement>(null);

  const ts = message.timestamp
    ? new Date(message.timestamp).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })
    : '';

  useEffect(() => {
    if (!isEditing) return;
    const handlePointerDownOutside = (e: MouseEvent | TouchEvent) => {
      if (editContainerRef.current && !editContainerRef.current.contains(e.target as Node)) {
        setIsEditing(false);
      }
    };
    document.addEventListener('pointerdown', handlePointerDownOutside);
    return () => document.removeEventListener('pointerdown', handlePointerDownOutside);
  }, [isEditing]);

  const handleEdit = () => {
    setEditValue(message.content);
    setIsEditing(true);
    setTimeout(() => textareaRef.current?.focus(), 50);
  };

  const handleCancelEdit = () => {
    setIsEditing(false);
    setEditValue(message.content);
  };

  const handleResend = async () => {
    const text = editValue.trim();
    if (!text) return;
    setIsEditing(false);
    if (agentRunning) agentEngine.cancel();
    const historyBefore = previousMessages.map(m => ({ role: m.role, content: m.content }));
    // Roll the workspace back to before this prompt's turn(s) *before* we
    // truncate them away, so edit-&-resend starts from the same state the
    // original prompt saw. Must read the doomed turn ids from the store
    // while they still exist.
    await storeActions.revertTurnsAfter(sessionId, previousMessages.length);
    storeActions.editMessage(sessionId, message.id, text);
    try {
      const currentStore = getStore();
      if (currentStore.modelStatus !== 'ready') await agentEngine.loadModel(currentStore.activeModel);
      await agentEngine.runConversation(sessionId, text, historyBefore);
    } catch (e) {
      console.error('Resend error:', e);
    }
  };

  const handleCopy = async () => {
    // Route through the host (wl-copy): navigator.clipboard is silently blocked
    // in the embedded QtWebEngine view.
    if (await bridge.copyToClipboard(message.content || '')) {
      setCopied(true);
      setTimeout(() => setCopied(false), 1500);
    }
  };

  return (
    <div className="user-bubble-wrap animate-fade-in">
      {/* Context attachments (images, files) stay outside the bubble as context */}
      {message.attachments && message.attachments.length > 0 && (
        <div className="user-bubble-attachments">
          {message.attachments.map(att => {
            if (!att || !att.path) return null;
            const isImg = att.kind === 'image' || /\.(png|jpe?g|gif|webp|svg)$/i.test(att.name || att.path);
            let src = att.path;
            if (isImg && !src.startsWith('data:')) {
              src = src.startsWith('file://') ? src : `file://${src}`;
            }
            if (isImg) {
              return (
                <div
                  key={att.path}
                  className="bubble-image-thumb"
                  onClick={() => setActiveLightbox(src)}
                  style={{ cursor: 'pointer' }}
                  data-tip="Click to view and zoom image"
                >
                  <img
                    src={src}
                    alt={att.name || 'image'}
                    onError={(e) => {
                      const parent = (e.currentTarget.parentElement as HTMLElement);
                      if (parent) parent.style.display = 'none';
                    }}
                  />
                </div>
              );
            }
            return (
              <span
                key={att.path}
                className="bubble-file-chip bubble-file-clickable"
                onClick={() => storeActions.openFileByPath(att.path)}
                style={{ cursor: 'pointer' }}
                data-tip={`Open ${att.name}`}
              >
                <FileIcon name={att.name} size={11} /> {att.name}
              </span>
            );
          })}
        </div>
      )}

      {/* User prompt bubble containing code section selection pills directly inline in markdown */}
      {!isEditing ? (
        <div className="user-bubble" onClick={handleEdit} style={{ cursor: 'pointer' }} data-tip="Click to edit prompt">
          <div className="user-bubble-markdown markdown-body">
            {renderMarkdown(message.content, '', message.selectionRefs)}
          </div>
        </div>
      ) : (
        <div className="user-bubble-edit" ref={editContainerRef}>
          {message.selectionRefs && message.selectionRefs.length > 0 && (
            <div className="selection-chip-row user-bubble-selections" style={{ marginBottom: '6px' }}>
              {message.selectionRefs.map((r, i) => (
                <SelectionChip key={`${r.path}:${r.startLine}:${r.endLine}:${i}`} sel={r} />
              ))}
            </div>
          )}
          <textarea
            ref={textareaRef}
            className="user-bubble-edit-textarea"
            value={editValue}
            onChange={e => setEditValue(e.target.value)}
            onKeyDown={e => {
              if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); handleResend(); }
              if (e.key === 'Escape') handleCancelEdit();
            }}
            onContextMenu={(e) => {
              e.preventDefault();
              e.stopPropagation();
              setContextMenuPos({ x: e.clientX, y: e.clientY });
            }}
            rows={3}
          />
          {contextMenuPos && (
            <PromptContextMenu
              x={contextMenuPos.x}
              y={contextMenuPos.y}
              targetEl={textareaRef.current}
              onClose={() => setContextMenuPos(null)}
            />
          )}
          <div className="user-bubble-edit-actions">
            <button className="bubble-edit-cancel" onClick={handleCancelEdit}>Cancel</button>
            <button className="bubble-edit-send" onClick={handleResend}>
              <RotateCcw size={11} />
              Resend
            </button>
          </div>
        </div>
      )}

      {/* Meta (timestamp + copy + edit) placed always BELOW the user bubble */}
      <div className="user-bubble-meta" style={{ marginTop: '2px' }}>
        {ts && <span className="bubble-timestamp">{ts}</span>}
        <div className="bubble-actions">
          <button className="bubble-action-btn" onClick={handleCopy} title="Copy">
            {copied ? <Check size={11} color="var(--accent-green)" /> : <Copy size={11} />}
          </button>
          <button className="bubble-action-btn" onClick={handleEdit} title="Edit & resend">
            <Edit2 size={11} />
          </button>
        </div>
      </div>

      {activeLightbox && (
        <ImageLightboxModal src={activeLightbox} onClose={() => setActiveLightbox(null)} />
      )}
    </div>
  );
};

/* ── Parent Agent Steps Container with Dynamic Gradient Handler ─────── */
function getStepSummary(blocks: MessageBlock[]): string {
  if (!blocks.length) return 'Agent steps';
  const last = blocks[blocks.length - 1];
  if (last.type === 'reasoning') return 'Thinking…';
  if (last.type === 'command') {
    const cmd = (last.tool.arguments as any)?.command || last.tool.name || 'command';
    return `Running: ${cmd.length > 42 ? cmd.slice(0, 39) + '…' : cmd}`;
  }
  if (last.type === 'activity') {
    const lastTool = last.tools[last.tools.length - 1];
    if (!lastTool) return 'Processing…';
    const name = lastTool.name;
    const args = lastTool.arguments || {};
    if (name === 'read_file') return `Reading ${(args.path || '').split('/').pop() || 'file'}`;
    if (name === 'write_file') return `Editing ${(args.path || '').split('/').pop() || 'file'}`;
    if (name === 'search_files') return `Searching for "${args.pattern || args.query || ''}"`;
    if (name === 'list_directory') return `Listing ${(args.path || '').split('/').pop() || 'directory'}`;
    if (name === 'grep_search') return `Searching workspace…`;
    if (name.startsWith('todo_')) return 'Updating tasks…';
    return `Executing ${name.replace(/_/g, ' ')}`;
  }
  return 'Processing steps…';
}

const StepsContainer: React.FC<{
  blocks: MessageBlock[];
  running: boolean;
  sessionId: string;
  messageId: string;
}> = ({ blocks, running, sessionId, messageId }) => {
  const [collapsed, setCollapsed] = useState(true);
  const stepsBottomRef = useRef<HTMLDivElement>(null);
  const summary = getStepSummary(blocks);

  useEffect(() => {
    if (!collapsed && stepsBottomRef.current) {
      stepsBottomRef.current.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
    }
  }, [collapsed]);

  return (
    <div className="agent-steps-container">
      <button
        type="button"
        className={`agent-steps-gradient-handler ${collapsed ? 'collapsed' : 'expanded'}`}
        onClick={() => setCollapsed(!collapsed)}
        data-tip={collapsed ? 'Click to expand steps' : 'Click to collapse steps'}
      >
        <span className="steps-handler-icon">
          {collapsed ? <ChevronRight size={13} /> : <ChevronDown size={13} />}
        </span>
        <span className="steps-handler-summary">{summary}</span>
        {running && <span className="steps-handler-pulse" />}
      </button>

      {!collapsed && (
        <div className="agent-steps-body animate-fade-in">
          {blocks.map((block, idx) => {
            const isLast = running && idx === blocks.length - 1;
            if (block.type === 'reasoning') {
              return <ReasoningSection key={block.id} content={block.content} live={isLast} />;
            }
            if (block.type === 'activity') {
              return <AgentActivity key={block.id} tools={block.tools} running={isLast} />;
            }
            if (block.type === 'command') {
              return (
                <div key={block.id} className="agent-tools-flow">
                  <ToolCard tool={block.tool} />
                </div>
              );
            }
            return null;
          })}

          <div className="agent-steps-collapse-footer">
            <button
              type="button"
              className="agent-steps-collapse-btn"
              onClick={() => setCollapsed(true)}
              data-tip="Collapse steps"
            >
              <ChevronUp size={12} />
              <span>Collapse steps</span>
            </button>
          </div>
          <div ref={stepsBottomRef} />
        </div>
      )}
    </div>
  );
};

/* ── Agent turn — clean, no avatar/name header ──────────────────────── */
const AgentTurn: React.FC<{
  sessionId: string;
  message: Message;
  isLast: boolean;
  agentRunning: boolean;
  previousMessages?: Message[];
}> = ({ sessionId, message, isLast, agentRunning, previousMessages = [] }) => {
  const [copied, setCopied] = useState(false);
  const [lightbox, setLightbox] = useState<string | null>(null);

  const ts = message.timestamp
    ? new Date(message.timestamp).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })
    : '';

  const taskComplete = message.tools?.find(tool => tool.name === 'task_complete' && tool.status === 'completed');
  const taskResult = taskComplete?.result as { summary?: string; remaining?: string; suggestions?: string[]; screenshots?: any[] } | undefined;
  const suggestions: string[] = taskResult?.suggestions || (taskComplete?.arguments as any)?.suggestions || [];
  const screenshots: any[] = taskResult?.screenshots || (taskComplete?.arguments as any)?.screenshots || [];
  const running = isLast && agentRunning;

  // Filter out scratch/temporary files so FilesChangedWidget only lists durable project edits
  const validDiffs = (message.diffs || []).filter(d => {
    if (!d.filePath) return false;
    if (d.filePath.startsWith('/tmp/') || d.filePath.endsWith('.tmp') || d.filePath.endsWith('.bak')) return false;
    return true;
  });

  // Deduplicate summary: if task complete summary exists, don't show identical markdown twice
  const isDuplicateSummary = (text: string) => {
    if (!taskResult?.summary) return false;
    const t = text.trim();
    const s = taskResult.summary.trim();
    return t === s || s.includes(t) || t.includes(s);
  };

  const handleCopy = async () => {
    // Route through the host (wl-copy): navigator.clipboard is silently blocked
    // in the embedded QtWebEngine view.
    const textToCopy = message.content || taskResult?.summary || '';
    if (await bridge.copyToClipboard(textToCopy)) {
      setCopied(true);
      setTimeout(() => setCopied(false), 1500);
    }
  };

  // Per-turn revert (P3 §3.7): only offered when this turn actually wrote
  // files (has diffs) and carries a turnId the runtime ledger can roll back.
  // Hidden while the turn is still running, and dims to a "reverted" state
  // once store.revertTurn has marked its diffs rejected.
  const touchedFiles = (message.diffs?.length || 0) > 0 || (message.blocks?.some(b => b.type === 'diff') ?? false);
  const diffsAllRejected = (() => {
    const ds = message.diffs || [];
    const bs = (message.blocks || []).filter(b => b.type === 'diff').map(b => (b as any).diff);
    const all = [...ds, ...bs];
    return all.length > 0 && all.every(d => d.status === 'rejected');
  })();
  const canRevert = !!message.turnId && touchedFiles && !running && !diffsAllRejected;
  const [reverting, setReverting] = useState(false);
  const handleRevert = () => {
    setReverting(true);
    void storeActions.revertTurn(sessionId, message.id).finally(() => setReverting(false));
  };

  // Fallback for messages persisted before the block model existed (or any
  // message that never got a blocks array attached) — reconstruct the old
  // fixed-order layout so old sessions don't render blank.
  const legacyElevatedCommandCards = !message.blocks ? (message.tools?.filter(tool =>
    (tool.name === 'exec_command' || tool.name === 'run_command') || (tool.status === 'error' && isElevatedTool(tool.name))
  ) || []) : [];

  return (
    <div className="agent-turn-flow animate-fade-in">
      <div className="agent-turn-body">
        {/* Blocks render in the order events actually happened: text,
            activity timelines, elevated command cards, and diffs can all
            appear and reappear as the turn progresses, instead of every
            widget being bunched before all of the response text. */}
        {/* Partition blocks: consecutive step blocks (reasoning, activity, command)
            grouped into StepsContainer blocks of up to 100 items each, while
            spec, diff, text, suggestions, verification, and steer pop up outside. */}
        {message.blocks && message.blocks.length > 0 ? (() => {
          type RenderItem =
            | { type: 'steps'; id: string; blocks: MessageBlock[] }
            | { type: 'block'; block: MessageBlock; isFinalPosition: boolean; isLastBlock: boolean };

          const renderItems: RenderItem[] = [];
          let stepBatch: MessageBlock[] = [];
          const total = message.blocks.length;

          for (let i = 0; i < total; i++) {
            const b = message.blocks[i];
            // Freely executed terminal commands stay inside the steps container;
            // only privilege escalation requests (sudo, permission denied, elevated auth) pop up outside.
            const isStep = b.type === 'reasoning' ||
              (b.type === 'activity' && !b.tools.some(t => isPrivilegeEscalationTool(t))) ||
              (b.type === 'command' && !isPrivilegeEscalationTool(b.tool));
            if (isStep) {
              stepBatch.push(b);
              if (stepBatch.length >= 100) {
                renderItems.push({ type: 'steps', id: `steps_${stepBatch[0].id}`, blocks: stepBatch });
                stepBatch = [];
              }
            } else {
              if (stepBatch.length > 0) {
                renderItems.push({ type: 'steps', id: `steps_${stepBatch[0].id}`, blocks: stepBatch });
                stepBatch = [];
              }
              renderItems.push({
                type: 'block',
                block: b,
                isFinalPosition: i === total - 1,
                isLastBlock: running && i === total - 1,
              });
            }
          }
          if (stepBatch.length > 0) {
            renderItems.push({ type: 'steps', id: `steps_${stepBatch[0].id}`, blocks: stepBatch });
          }

          return renderItems.map(item => {
            if (item.type === 'steps') {
              return (
                <StepsContainer
                  key={item.id}
                  blocks={item.blocks}
                  running={running}
                  sessionId={sessionId}
                  messageId={message.id}
                />
              );
            }
            const { block, isFinalPosition, isLastBlock } = item;
            if (block.type === 'text') {
              // Deduplicate if task complete card is showing this summary
              if (taskComplete && isDuplicateSummary(block.content)) {
                return null;
              }
              return isFinalPosition
                ? <React.Fragment key={block.id}>{renderMarkdown(block.content)}</React.Fragment>
                : <InterstitialLine key={block.id} text={block.content} />;
            }
            if (block.type === 'diff') {
              // File diffs are reviewed directly on the canvas and summarized in FilesChangedWidget
              return null;
            }
            if (block.type === 'command') {
              return (
                <div key={block.id} className="agent-tools-flow" style={{ marginTop: '4px' }}>
                  <ToolCard tool={block.tool} />
                </div>
              );
            }
            if (block.type === 'activity') {
              return (
                <div key={block.id} className="agent-tools-flow" style={{ marginTop: '4px' }}>
                  <AgentActivity tools={block.tools} running={isLastBlock} />
                </div>
              );
            }
            if (block.type === 'steer') {
              return <SteerMarker key={block.id} content={block.content} />;
            }
            if (block.type === 'suggestions') {
              return <SuggestionChips key={block.id} data={block.suggestions} />;
            }
            if (block.type === 'spec') {
              return (
                <SpecCard
                  key={block.id}
                  markdown={block.markdown}
                  status={block.status}
                  actionable={running && isFinalPosition && getStore().specApprovalPending}
                />
              );
            }
            if (block.type === 'verification') {
              return (
                <VerificationCard
                  key={block.id}
                  command={block.command}
                  status={block.status}
                  exitCode={block.exitCode}
                  output={block.output}
                  passed={block.passed}
                />
              );
            }
            return null;
          });
        })() : (
          <>
            {message.tools && message.tools.length > 0 && <AgentActivity tools={message.tools} running={running} />}
            {legacyElevatedCommandCards.length > 0 && (
              <div className="agent-tools-flow">
                {legacyElevatedCommandCards.map(tool => <ToolCard key={tool.id} tool={tool} />)}
              </div>
            )}
            {(!taskComplete || !isDuplicateSummary(message.content || '')) && message.content && renderMarkdown(message.content)}
          </>
        )}

        {/* Quest plan: shown below steps/text blocks while agent is working, hidden on task complete */}
        {running && !taskComplete && (() => {
          const plan = deriveLivePlan([message]);
          return plan.length > 0 ? <PlanChecklistCard tasks={plan} running={running} /> : null;
        })()}

        {/* Task complete: end-of-turn summary/suggestions, after every block */}
        {taskComplete && taskResult?.summary && (
          <TaskCompleteWidget
            summary={taskResult.summary}
            remaining={taskResult?.remaining}
            suggestions={suggestions}
            screenshots={screenshots}
            onOpenImage={setLightbox}
          />
        )}

        {/* Files changed widget: persistent record of modified files in this turn */}
        {validDiffs.length > 0 && (
          <FilesChangedWidget diffs={validDiffs} />
        )}

        {/* Attachments from assistant */}
        {message.attachments && message.attachments.length > 0 && (
          <div style={{ display: 'flex', flexWrap: 'wrap', gap: '6px', marginTop: '8px' }}>
            {message.attachments.map((att) => {
              const source = `file://${att.path}`;
              if (att.kind === 'image') {
                return (
                  <button key={att.path} type="button" onClick={() => setLightbox(source)}
                    style={{ padding: 0, border: '1px solid var(--border-subtle)', borderRadius: 'var(--radius-sm)', overflow: 'hidden', background: 'transparent', cursor: 'zoom-in' }}>
                    <img src={source} alt={att.name} style={{ width: 96, height: 72, objectFit: 'cover', display: 'block' }} />
                  </button>
                );
              }
              if (att.kind === 'video') {
                return <video key={att.path} src={source} controls style={{ maxWidth: 220, maxHeight: 120, borderRadius: 'var(--radius-sm)' }} />;
              }
              return <span key={att.path} className="bubble-file-chip"><FileIcon name={att.name} size={11} /> {att.name}</span>;
            })}
          </div>
        )}

        {/* Command widget */}
        {message.command && (
          <div style={{ marginTop: '10px' }}>
            <CommandWidget sessionId={sessionId} messageId={message.id} command={message.command} />
          </div>
        )}

        {/* Meta controls (timestamp + copy + revert) moved always BELOW the agent loop output */}
        {(message.content || taskComplete) && (
          <div className="agent-turn-meta" style={{ marginTop: '6px' }}>
            {ts && <span className="bubble-timestamp" style={{ marginLeft: 0 }}>{ts}</span>}
            {(message.content || taskResult?.summary) && (
              <button className="bubble-action-btn" onClick={handleCopy} title="Copy response">
                {copied ? <Check size={10} color="#22c55e" /> : <Copy size={10} />}
              </button>
            )}
            {canRevert && (
              <button
                className="bubble-action-btn agent-turn-revert"
                onClick={handleRevert}
                disabled={reverting}
                title="Revert this turn's file changes"
              >
                <RotateCcw size={10} />
                <span>{reverting ? 'Reverting…' : 'Revert turn'}</span>
              </button>
            )}
          </div>
        )}
      </div>

      {lightbox && (
        <div onClick={() => setLightbox(null)} style={{ position: 'fixed', inset: 0, zIndex: 200, background: 'rgba(0,0,0,.82)', display: 'flex', alignItems: 'center', justifyContent: 'center', cursor: 'zoom-out' }}>
          <img src={lightbox} alt="Attachment preview" style={{ maxWidth: '90vw', maxHeight: '90vh', objectFit: 'contain' }} />
        </div>
      )}
    </div>
  );
};

/* ── Tool card ──────────────────────────────────────────────────────── */
const TOOL_META: Record<string, { icon: React.ReactNode; color: string; label: (args: any) => string }> = {
  web_search:     { icon: <Globe size={13} />,     color: 'var(--matugen-primary, #a0c9dc)',   label: a => `Search: "${a?.query || a?.q || ''}"` },
  read_file:      { icon: <FileText size={13} />,  color: 'var(--matugen-secondary, #b2cbd6)', label: a => `Read: ${(a?.path || a?.file_path || '').split('/').pop() || a?.path || ''}` },
  write_file:     { icon: <FileDiff size={13} />,  color: 'var(--matugen-primary, #a0c9dc)',  label: a => `Write: ${(a?.path || a?.file_path || '').split('/').pop() || a?.path || ''}` },
  list_directory: { icon: <Folder size={13} />,    color: 'var(--matugen-secondary, #b2cbd6)', label: a => `List: ${a?.path || a?.directory || '.'}` },
  exec_command:   { icon: <Terminal size={13} />,  color: 'var(--matugen-primary, #a0c9dc)',    label: a => `$ ${a?.command || a?.cmd || ''}` },
  run_command:    { icon: <Terminal size={13} />,  color: 'var(--matugen-primary, #a0c9dc)',    label: a => `$ ${a?.command || a?.cmd || ''}` },
  task_complete:  { icon: <CheckCircle size={13} />, color: 'var(--matugen-primary, #a0c9dc)', label: () => 'Task complete' },
};

const ToolCard: React.FC<{ tool: ToolCallData }> = ({ tool }) => {
  const isElevated = isPrivilegeEscalationTool(tool);
  const [collapsed, setCollapsed] = useState(!isElevated);
  const meta = TOOL_META[tool.name] || {
    icon: <FileText size={13} />, color: 'var(--matugen-secondary, #b2cbd6)',
    label: () => tool.name,
  };

  return (
    <div className={`tool-card ${isElevated ? 'tool-card-elevated' : ''}`}>
      <div className="tool-card-header" onClick={() => setCollapsed(!collapsed)}>
        <div style={{ display: 'flex', alignItems: 'center', gap: '7px', color: isElevated ? 'var(--matugen-error, #ef4444)' : meta.color, flex: 1, overflow: 'hidden' }}>
          {collapsed
            ? <ChevronRight size={12} color="var(--matugen-secondary, #b2cbd6)" />
            : <ChevronDown size={12} color="var(--matugen-secondary, #b2cbd6)" />}
          {isElevated ? <Lock size={13} color="var(--matugen-error, #ef4444)" /> : meta.icon}
          <span style={{ fontFamily: 'var(--font-mono)', color: 'var(--text-secondary)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
            {meta.label(tool.arguments)}
          </span>
          {isElevated && (
            <span style={{
              fontSize: '9.5px',
              fontWeight: 700,
              textTransform: 'uppercase',
              letterSpacing: '0.5px',
              padding: '1px 6px',
              borderRadius: '4px',
              background: 'color-mix(in srgb, var(--matugen-error, #ef4444) 16%, transparent)',
              color: 'var(--matugen-error, #ef4444)',
              border: '1px solid color-mix(in srgb, var(--matugen-error, #ef4444) 35%, transparent)',
              display: 'inline-flex',
              alignItems: 'center',
              gap: '3px',
              flexShrink: 0
            }}>
              <Lock size={9} />
              Elevated
            </span>
          )}
        </div>
        <div style={{ display: 'flex', alignItems: 'center', gap: '5px', flexShrink: 0 }}>
          {tool.status === 'completed'
            ? <CheckCircle size={12} color="#22c55e" />
            : tool.status === 'error'
            ? <CheckCircle size={12} color="#ef4444" />
            : <Clock size={12} color="var(--matugen-secondary, #b2cbd6)" style={{ animation: 'spin 2s linear infinite' }} />}
          <span style={{ fontSize: '10px', color: tool.status === 'error' ? '#ef4444' : tool.status === 'completed' ? '#22c55e' : 'var(--text-muted)' }}>{tool.status}</span>
        </div>
      </div>

      {!collapsed && (tool.result || tool.arguments) && (
        <div className="tool-card-body">
          {tool.arguments && (
            <div style={{ marginBottom: tool.result ? '6px' : 0, color: 'var(--text-muted)' }}>
              <span style={{ color: 'var(--matugen-primary, #a0c9dc)', fontWeight: 600 }}>args: </span>
              {JSON.stringify(tool.arguments)}
            </div>
          )}
          {tool.result && (
            <pre style={{ margin: 0, whiteSpace: 'pre-wrap', color: tool.status === 'error' ? '#ef4444' : 'var(--text-secondary)' }}>
              {typeof tool.result === 'string' ? tool.result : JSON.stringify(tool.result, null, 2)}
            </pre>
          )}
          {isElevated && tool.status === 'error' && (
            <button
              type="button"
              style={{
                background: 'var(--matugen-primary, #a0c9dc)',
                color: 'var(--matugen-on-primary, #003544)',
                border: 'none',
                borderRadius: '4px',
                padding: '4px 9px',
                fontSize: '11px',
                fontWeight: 600,
                cursor: 'pointer',
                display: 'inline-flex',
                alignItems: 'center',
                gap: '5px',
                marginTop: '8px'
              }}
              onClick={(e) => {
                e.stopPropagation();
                const path = (tool.arguments as any)?.path || '';
                storeActions.openPasswordPrompt(path, undefined, 'file', 'canvas');
              }}
            >
              <Lock size={11} />
              Authenticate Superuser
            </button>
          )}
        </div>
      )}
    </div>
  );
};
