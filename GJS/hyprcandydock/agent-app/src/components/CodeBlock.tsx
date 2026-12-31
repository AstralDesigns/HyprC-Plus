import React, { useMemo, useRef, useState } from 'react';
import Editor, { OnMount } from '@monaco-editor/react';
import { ChevronDown, ChevronRight, Copy, Check, Code2 } from 'lucide-react';
import { registerMonacoThemes, monacoEditorFontFamily } from '../utils/monacoThemes';
import { registerCustomLanguages } from '../utils/monacoLanguages';
import { useStore } from '../store';
import { bridge } from '../bridge';

/**
 * Read-only Monaco viewer for fenced code blocks inside markdown (canvas preview
 * and the chat task-complete summary). Mirrors the diff-card chrome — a slim
 * header with the language label + copy affordance and a bordered body — but
 * shows just the code, not a two-pane diff. The editor lazy-mounts the first
 * time it scrolls into view so a document with many blocks stays responsive,
 * and its height is derived from the line count (capped) with an expand toggle
 * for anything taller than the cap.
 */
const LINE_H = 19;       // px per code line at the default font size
const PAD = 14;          // vertical chrome inside the editor body
const COLLAPSED_MAX = 320; // px — taller blocks start collapsed behind a toggle

interface CodeBlockProps {
  code: string;
  lang?: string;
}

export const CodeBlock: React.FC<CodeBlockProps> = ({ code, lang }) => {
  const [store] = useStore();
  const [expanded, setExpanded] = useState(false);
  const [copied, setCopied] = useState(false);
  const [mounted, setMounted] = useState(false);
  const wrapRef = useRef<HTMLDivElement>(null);

  const trimmed = code.replace(/\n$/, '');
  const lineCount = useMemo(() => trimmed.split('\n').length, [trimmed]);
  const natural = lineCount * LINE_H + PAD;
  const overflows = natural > COLLAPSED_MAX;
  const height = !overflows || expanded ? natural : COLLAPSED_MAX;

  const theme = store.monacoTheme === 'matugen' || !store.monacoTheme ? 'matugen' : store.monacoTheme;
  const label = (lang || 'text').toLowerCase();

  // Viewport-gated mount: spin up a Monaco model only while near the viewport
  // and dispose it when scrolled far out of view, so long chats/docs with many
  // code blocks hold only ~1-2 live Monaco instances instead of dozens.
  React.useEffect(() => {
    const el = wrapRef.current;
    if (!el) return;
    if (typeof IntersectionObserver === 'undefined') { setMounted(true); return; }
    const io = new IntersectionObserver((entries) => {
      const visible = entries.some((e) => e.isIntersecting);
      setMounted(visible);
    }, { rootMargin: '400px' });
    io.observe(el);
    return () => io.disconnect();
  }, []);

  const onMount: OnMount = (editor, monaco) => {
    try { editor.updateOptions({ readOnly: true, domReadOnly: true }); } catch { /* noop */ }
    void monaco;
  };

  const handleCopy = async () => {
    if (await bridge.copyToClipboard(trimmed)) {
      setCopied(true);
      setTimeout(() => setCopied(false), 1500);
    }
  };

  return (
    <div className="code-card" ref={wrapRef}>
      <div className="code-card-header" onClick={() => overflows && setExpanded((v) => !v)}>
        <div className="code-card-title">
          <Code2 size={13} color="var(--matugen-primary, #a0c9dc)" />
          <span className="code-card-lang">{label}</span>
          <span className="code-card-lines">{lineCount} {lineCount === 1 ? 'line' : 'lines'}</span>
        </div>
        <div className="code-card-actions" onClick={(e) => e.stopPropagation()}>
          <button type="button" className="code-card-icon-btn" onClick={handleCopy} title="Copy code">
            {copied ? <Check size={12} color="var(--accent-green, #22c55e)" /> : <Copy size={12} />}
          </button>
          {overflows && (
            <button
              type="button"
              className="code-card-icon-btn"
              onClick={() => setExpanded((v) => !v)}
              title={expanded ? 'Collapse' : 'Expand'}
            >
              {expanded ? <ChevronDown size={13} /> : <ChevronRight size={13} />}
            </button>
          )}
        </div>
      </div>
      <div className="code-card-body" style={{ height }}>
        {mounted ? (
          <Editor
            height="100%"
            language={label}
            value={trimmed}
            theme={theme}
            onMount={onMount}
            beforeMount={(monaco) => { registerMonacoThemes(monaco); registerCustomLanguages(monaco); }}
            options={{
              readOnly: true,
              domReadOnly: true,
              minimap: { enabled: false },
              lineNumbers: 'on',
              glyphMargin: false,
              folding: true,
              wordWrap: 'on',
              scrollBeyondLastLine: false,
              automaticLayout: true,
              renderLineHighlight: 'line',
              fontSize: 12.5,
              fontFamily: monacoEditorFontFamily(store.editorFontFamily),
              contextmenu: false,
              renderWhitespace: 'none',
              overviewRulerLanes: 0,
              hideCursorInOverviewRuler: true,
              overviewRulerBorder: false,
              scrollbar: { verticalScrollbarSize: 8, horizontalScrollbarSize: 8, useShadows: false },
              padding: { top: 7, bottom: 7 },
            }}
          />
        ) : (
          <pre className="code-card-fallback"><code>{trimmed}</code></pre>
        )}
      </div>
    </div>
  );
};
