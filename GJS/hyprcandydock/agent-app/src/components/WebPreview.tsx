import React, { useEffect, useRef, useState } from 'react';
import { Home, RotateCw, ArrowLeft, ArrowRight, CornerDownLeft, ExternalLink } from 'lucide-react';
import { bridge } from '../bridge';
import { storeActions, FilePane } from '../store';

const SEARX_BASE = 'http://127.0.0.1:8080';

/**
 * Normalize user input like the launcher web-search tab:
 * - explicit scheme -> keep as-is
 * - localhost / IPv4 (with optional :port/path) -> http://
 * - domain.tld -> https://
 * - anything else -> SearXNG search query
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
  return `${SEARX_BASE}/?q=${encodeURIComponent(s)}`;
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
  const frameRef = useRef<HTMLIFrameElement>(null);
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

  const navigateTo = (url: string) => {
    if (!url) return;
    setLoaded(false);
    storeActions.navigatePreview(pane.id, url);
  };

  const go = (raw: string) => {
    const url = normalizePreviewUrl(raw);
    if (!url) return;
    navigateTo(url);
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
          title="Home (SearXNG)"
          onClick={() => navigateTo(SEARX_BASE)}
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
            placeholder="Search or enter URL (e.g. localhost:5173, youtube.com)"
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