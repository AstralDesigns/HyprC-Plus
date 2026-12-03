import React, { useEffect, useRef, useState } from 'react';
import { Home, RotateCw, ArrowLeft, ArrowRight, CornerDownLeft, ExternalLink } from 'lucide-react';
import { bridge } from '../bridge';
import { storeActions, FilePane } from '../store';

/**
 * Home for this pane is an empty path, which `src` below renders as
 * `about:blank`. The workspace preview is a plain "load this site" surface:
 * metasearch (SearXNG) belongs to the launcher's Web-Search tab and to the
 * agent's web_search tool, so nothing in here points at, starts or stops that
 * container.
 */
const PREVIEW_HOME = '';

/**
 * Normalize user input to a directly loadable address:
 * - explicit scheme -> keep as-is
 * - localhost / IPv4 (with optional :port/path) -> http://
 * - domain.tld -> https://
 * - anything else -> '' (not an address: the caller keeps the current page and
 *   shows a hint instead of quietly sending the text to a search engine)
 */
function normalizePreviewUrl(raw: string): string {
  const s = raw.trim();
  if (!s) return '';
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(s)) return s;
  if (/^(localhost|\d{1,3}(?:\.\d{1,3}){3})(:\d+)?(\/.*)?$/i.test(s)) {
    return `http://${s}`;
  }
  if (/^[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}(:\d+)?(\/.*)?$/.test(s)) {
    return `https://${s}`;
  }
  // Plain text is no longer turned into a search URL, so say so instead of
  // swallowing the Enter key.
  return '';
}

/**
 * Live web-app / website preview pane. The iframe is `credentialless` so it
 * survives the loopback origin's COEP require-corp (a plain cross-origin
 * iframe is blocked there); the agent drives this very same page over CDP
 * (web_preview_* tools), so what the user sees is what the agent tests.
 * The page itself stays unthemed (true-to-life); only our chrome is themed.
 */
export const WebPreview: React.FC<{ pane: FilePane }> = ({ pane }) => {
  const [addr, setAddr] = useState(pane.path || '');
  const [focused, setFocused] = useState(false);
  const [loaded, setLoaded] = useState(false);
  const [nonce, setNonce] = useState(0);
  const [history, setHistory] = useState<string[]>(() => (pane.path ? [pane.path] : []));
  const [histIdx, setHistIdx] = useState(() => (pane.path ? 0 : -1));
  const [hint, setHint] = useState('');
  const frameRef = useRef<HTMLIFrameElement>(null);
  const hintTimer = useRef<number | undefined>(undefined);
  const src = pane.path || 'about:blank';

  // Agent-side navigation (web_preview_open) swaps pane.path under us.
  useEffect(() => {
    const next = pane.path || '';
    setAddr(next);
    setLoaded(false);
    if (next) {
      setHistory(prev => {
        if (prev[histIdx] === next) return prev;
        const sliced = prev.slice(0, histIdx + 1);
        const updated = [...sliced, next];
        setHistIdx(updated.length - 1);
        return updated;
      });
    }
  }, [pane.path]);

  const showHint = (msg: string) => {
    setHint(msg);
    window.clearTimeout(hintTimer.current);
    hintTimer.current = window.setTimeout(() => setHint(''), 2800);
  };

  useEffect(() => () => window.clearTimeout(hintTimer.current), []);

  const navigateTo = (url: string) => {
    if (!url) return;
    setLoaded(false);
    storeActions.navigatePreview(pane.id, url);
  };

  const go = (raw: string) => {
    const url = normalizePreviewUrl(raw);
    if (!url) {
      if (raw.trim()) showHint('Enter a URL or host:port — search lives in the Web tab');
      return;
    }
    navigateTo(url);
  };

  /** Blank the pane back to its fresh-open state (no page, no history). */
  const goHome = () => {
    setHint('');
    setAddr('');
    setHistory([]);
    setHistIdx(-1);
    setLoaded(false);
    storeActions.navigatePreview(pane.id, PREVIEW_HOME);
  };

  const canGoBack = histIdx > 0;
  const canGoForward = histIdx >= 0 && histIdx < history.length - 1;

  const goBack = () => {
    if (!canGoBack) return;
    const nextIdx = histIdx - 1;
    setHistIdx(nextIdx);
    navigateTo(history[nextIdx]);
  };

  const goForward = () => {
    if (!canGoForward) return;
    const nextIdx = histIdx + 1;
    setHistIdx(nextIdx);
    navigateTo(history[nextIdx]);
  };

  return (
    <div className="canvas-preview-pane web-preview-pane">
      <div className="canvas-preview-bar web-preview-bar">
        <button
          type="button"
          className="web-preview-btn"
          title="Home (blank page)"
          onClick={goHome}
        >
          <Home size={14} />
        </button>
        <button
          type="button"
          className="web-preview-btn"
          title="Reload preview"
          onClick={() => { setLoaded(false); setNonce(n => n + 1); }}
        >
          <RotateCw size={13} />
        </button>
        <button
          type="button"
          className="web-preview-btn"
          title="Back"
          disabled={!canGoBack}
          onClick={goBack}
        >
          <ArrowLeft size={14} />
        </button>

        <div className={`web-preview-addr-wrap ${focused ? 'focused' : ''}`}>
          <input
            className="web-preview-addr"
            value={addr}
            spellCheck={false}
            placeholder="Enter a URL (e.g. localhost:5173, youtube.com)"
            onChange={e => setAddr(e.target.value)}
            onFocus={e => { setFocused(true); e.target.select(); }}
            onBlur={() => setFocused(false)}
            onKeyDown={e => {
              if (e.key === 'Enter') {
                go(addr);
                (e.target as HTMLInputElement).blur();
              } else if (e.key === 'Escape') {
                setAddr(pane.path || '');
                (e.target as HTMLInputElement).blur();
              }
            }}
            aria-label="Preview address"
          />
          {focused && (
            <button
              type="button"
              className="web-preview-go-btn"
              title="Go"
              onMouseDown={e => { e.preventDefault(); go(addr); }}
            >
              <CornerDownLeft size={13} />
            </button>
          )}
        </div>
        {hint && (
          <span
            className="web-preview-hint"
            style={{
              flex: '0 1 auto',
              minWidth: 0,
              fontSize: '10px',
              whiteSpace: 'nowrap',
              overflow: 'hidden',
              textOverflow: 'ellipsis',
              color: 'var(--matugen-error, #e06c75)',
            }}
          >
            {hint}
          </span>
        )}

        <button
          type="button"
          className="web-preview-btn"
          title="Forward"
          disabled={!canGoForward}
          onClick={goForward}
        >
          <ArrowRight size={14} />
        </button>
        <span
          className={`web-preview-dot ${loaded ? 'web-preview-dot-live' : ''}`}
          title={loaded ? 'Page loaded' : 'Loading…'}
        />
        <button
          type="button"
          className="web-preview-btn"
          title="Open in system browser"
          disabled={!pane.path}
          onClick={() => bridge.openExternalUrl(src)}
        >
          <ExternalLink size={13} />
        </button>
      </div>
      <iframe
        key={nonce}
        ref={frameRef}
        src={src}
        className="canvas-preview-frame web-preview-frame"
        style={{ colorScheme: 'dark' }}
        title={pane.name || 'Web preview'}
        onLoad={() => setLoaded(true)}
        {...({ credentialless: '' } as any)}
      />
    </div>
  );
};