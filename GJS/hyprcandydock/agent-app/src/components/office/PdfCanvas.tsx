import React, { useCallback, useEffect, useRef, useState } from 'react';
import { ZoomIn, ZoomOut, FileText, Sparkles, AlertTriangle, FolderOpen, Printer, Sidebar, RotateCw, Maximize, Search, ListTree, ArrowUp, ArrowDown, X } from 'lucide-react';
import { pdfjsLib, ensurePdfWorker } from './pdfWorker';
import type { PDFDocumentProxy, PageViewport } from 'pdfjs-dist';
import { type FilePane, storeActions } from '../../store';
import { bridge } from '../../bridge';
import { getMediaUrl } from '../../utils/media';
import { pushToComposer } from './officeAgent';
import { OfficeSelect } from './officeControls';

// ═══════════════════════════════════════════════════════════════════════════
//  PdfCanvas.tsx — a full-featured PDF reader canvas built on pdf.js (bundled,
//  worker inlined so it loads on the app's loopback origin). It surfaces the
//  reader capabilities pdf.js already offers rather than re-inventing them:
//  per-page rendering with zoom presets / fit-width / rotate, a sidebar with
//  three tabs (thumbnail rail, document OUTLINE parsed from the PDF's own
//  bookmark tree via doc.getOutline(), and full-text SEARCH that indexes the
//  real text layer and paints on-page highlight rectangles), page navigation,
//  and "Ask agent" which extracts the text layer into the composer as context.
//  PDF is a viewer only (never round-tripped to a text master).
// ═══════════════════════════════════════════════════════════════════════════

ensurePdfWorker();

interface Props { pane: FilePane }
const MAX_TEXT_CHARS = 24000;
type SideTab = 'thumbs' | 'outline' | 'search';
interface OutlineNode { title: string; page: number; children: OutlineNode[] }
interface Match { page: number; snippet: string }

/** Bounding rectangle (in rendered-canvas CSS px) of a text item under a viewport. */
function itemRect(viewport: PageViewport, it: any): { left: number; top: number; width: number; height: number } | null {
  const x = it.transform[4];
  const y = it.transform[5];
  const [x1, y1] = viewport.convertToViewportPoint(x, y);
  const [x2, y2] = viewport.convertToViewportPoint(x + (it.width || 0), y - (it.height || 0));
  const left = Math.min(x1, x2);
  const top = Math.min(y1, y2);
  const width = Math.abs(x2 - x1);
  const height = Math.abs(y2 - y1);
  if (width <= 0 || height <= 0) return null;
  return { left, top, width, height };
}

const ZOOM_PRESETS = [
  { value: 'fit', label: 'Fit width' },
  { value: '50', label: '50%' }, { value: '75', label: '75%' }, { value: '100', label: '100%' },
  { value: '125', label: '125%' }, { value: '150', label: '150%' }, { value: '200', label: '200%' },
  { value: '300', label: '300%' },
];

export const PdfCanvas: React.FC<Props> = ({ pane }) => {
  const containerRef = useRef<HTMLDivElement>(null);
  const thumbsRef = useRef<HTMLDivElement>(null);
  const scrollRef = useRef<HTMLDivElement>(null);
  const docRef = useRef<PDFDocumentProxy | null>(null);
  const searchInputRef = useRef<HTMLInputElement>(null);
  // Per-page rendered viewport, so search highlights track the current zoom/rotation.
  const viewportRef = useRef<Map<number, PageViewport>>(new Map());
  // Cached text layer per page (viewport-independent), filled once per document.
  const textItemsRef = useRef<Map<number, any[]>>(new Map());
  // Monotonic render tokens. renderAll/renderThumbs clear their host and then
  // append one canvas per page across many awaits, so two overlapping runs (the
  // status-driven effect firing while a previous async render is still mid-loop,
  // or rapid zoom/rotate changes) would interleave and paint page 1 (and every
  // page) TWICE. Each run stamps its token and bails the moment a newer run
  // supersedes it, so only the latest render ever touches the DOM.
  const renderSeq = useRef(0);
  const thumbSeq = useRef(0);

  const [pages, setPages] = useState(0);
  const [zoom, setZoom] = useState(1.1);
  const [fitWidth, setFitWidth] = useState(false);
  const [rotate, setRotate] = useState(0);
  const [sidebar, setSidebar] = useState(true);
  const [sideTab, setSideTab] = useState<SideTab>('thumbs');
  const [cur, setCur] = useState(1);
  const [status, setStatus] = useState<'loading' | 'ready' | 'error'>('loading');
  const [outline, setOutline] = useState<OutlineNode[]>([]);
  const [query, setQuery] = useState('');
  const [matches, setMatches] = useState<Match[]>([]);
  const [activeMatch, setActiveMatch] = useState(0);

  const effectiveScale = useCallback((pageW: number, hostW: number) => {
    if (fitWidth && hostW > 0) return (hostW - 40) / pageW;
    return zoom;
  }, [fitWidth, zoom]);

  const renderAll = useCallback(async (rot: number) => {
    const doc = docRef.current;
    const host = containerRef.current;
    if (!doc || !host) return;
    const seq = ++renderSeq.current;
    const hostW = scrollRef.current?.clientWidth || 900;
    host.innerHTML = '';
    viewportRef.current.clear();
    for (let p = 1; p <= doc.numPages; p++) {
      const page = await doc.getPage(p);
      if (seq !== renderSeq.current) return; // superseded by a newer render
      const vbase = page.getViewport({ scale: 1, rotation: rot });
      const scale = effectiveScale(vbase.width, hostW);
      const viewport = page.getViewport({ scale, rotation: rot });
      viewportRef.current.set(p, viewport);
      const canvas = document.createElement('canvas');
      canvas.width = Math.floor(viewport.width);
      canvas.height = Math.floor(viewport.height);
      canvas.className = 'office-pdf-page';
      const ctx = canvas.getContext('2d');
      if (!ctx) continue;
      const wrap = document.createElement('div');
      wrap.className = 'office-pdf-pagewrap';
      wrap.dataset.page = String(p);
      wrap.appendChild(canvas);
      host.appendChild(wrap);
      await page.render({ canvasContext: ctx, viewport }).promise;
      if (seq !== renderSeq.current) return; // a newer render cleared the host
    }
    applyHighlights(query);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [effectiveScale, query]);

  // Paint / clear on-page highlight rectangles for the current query.
  const applyHighlights = (q: string) => {
    const host = containerRef.current;
    if (!host) return;
    host.querySelectorAll('.office-pdf-highlight').forEach((el) => el.remove());
    const needle = q.trim().toLowerCase();
    if (!needle) { setMatches([]); setActiveMatch(0); return; }
    const found: Match[] = [];
    for (let p = 1; p <= pages; p++) {
      const vp = viewportRef.current.get(p);
      const items = textItemsRef.current.get(p);
      const wrap = host.querySelector<HTMLElement>(`[data-page="${p}"]`);
      if (!vp || !items || !wrap) continue;
      let pageMatched = false;
      let snippet = '';
      for (const it of items) {
        if (typeof it.str !== 'string' || !it.str.trim()) continue;
        if (it.str.toLowerCase().includes(needle)) {
          const r = itemRect(vp, it);
          if (!r) continue;
          const hl = document.createElement('span');
          hl.className = 'office-pdf-highlight';
          hl.style.left = `${r.left}px`;
          hl.style.top = `${r.top}px`;
          hl.style.width = `${r.width}px`;
          hl.style.height = `${r.height}px`;
          wrap.appendChild(hl);
          if (!pageMatched) { snippet = it.str.trim(); }
          pageMatched = true;
        }
      }
      if (pageMatched) found.push({ page: p, snippet: snippet.slice(0, 90) });
      if (found.length >= 300) break;
    }
    setMatches(found);
    setActiveMatch(0);
  };

  const ensureTextLayer = useCallback(async (doc: PDFDocumentProxy) => {
    if (textItemsRef.current.size) return;
    for (let p = 1; p <= doc.numPages; p++) {
      const page = await doc.getPage(p);
      const tc = await page.getTextContent();
      textItemsRef.current.set(p, tc.items.filter((it: any) => typeof it?.str === 'string'));
      if (textItemsRef.current.size >= 500) break;
    }
  }, []);

  const buildOutline = useCallback(async (doc: PDFDocumentProxy) => {
    try {
      const raw = await doc.getOutline();
      if (!raw || !raw.length) { setOutline([]); return; }
      async function walk(items: any[]): Promise<OutlineNode[]> {
        const out: OutlineNode[] = [];
        for (const it of items) {
          let page = 0;
          try {
            let dest = it.dest;
            if (typeof dest === 'string') dest = await doc.getDestination(dest);
            if (Array.isArray(dest) && dest[0]) page = (await doc.getPageIndex(dest[0])) + 1;
          } catch { /* unresolved destination */ }
          out.push({ title: it.title || '(untitled)', page, children: it.items?.length ? await walk(it.items) : [] });
        }
        return out;
      }
      setOutline(await walk(raw));
    } catch { setOutline([]); }
  }, []);

  useEffect(() => {
    let cancelled = false;
    setPages(0); setCur(1); setStatus('loading'); setOutline([]); setMatches([]); setQuery('');
    textItemsRef.current = new Map();
    viewportRef.current = new Map();
    const url = pane.path ? getMediaUrl(pane.path) : '';
    if (!url) { setStatus('error'); return; }
    (async () => {
      try {
        const task = pdfjsLib.getDocument({ url });
        const doc = await task.promise;
        if (cancelled) { void doc.destroy(); return; }
        docRef.current = doc;
        setPages(doc.numPages);
        // Flipping status to 'ready' fires the [zoom, fitWidth, rotate, status]
        // and [rotate, status] effects, which run the single renderAll +
        // renderThumbs pass. Calling them directly here too was what raced the
        // effects and duplicated page 1 in the thumbnail rail (and main view).
        setStatus('ready');
        void ensureTextLayer(doc);
        void buildOutline(doc);
      } catch (e) {
        console.warn('PDF load failed:', e);
        if (!cancelled) setStatus('error');
      }
    })();
    return () => { cancelled = true; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pane.path]);

  useEffect(() => { if (status === 'ready') void renderAll(rotate); /* eslint-disable-next-line */ }, [zoom, fitWidth, rotate, status]);
  useEffect(() => { if (status === 'ready') void renderThumbs(rotate); /* eslint-disable-next-line */ }, [rotate, status]);

  const renderThumbs = useCallback(async (rot: number) => {
    const doc = docRef.current;
    const host = thumbsRef.current;
    if (!doc || !host) return;
    const seq = ++thumbSeq.current;
    host.innerHTML = '';
    for (let p = 1; p <= doc.numPages; p++) {
      const page = await doc.getPage(p);
      if (seq !== thumbSeq.current) return; // superseded by a newer render
      const viewport = page.getViewport({ scale: 0.2, rotation: rot });
      const canvas = document.createElement('canvas');
      canvas.width = Math.floor(viewport.width);
      canvas.height = Math.floor(viewport.height);
      const ctx = canvas.getContext('2d');
      if (!ctx) continue;
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'office-pdf-thumb';
      btn.dataset.page = String(p);
      const label = document.createElement('span');
      label.className = 'office-pdf-thumb-num';
      label.textContent = String(p);
      btn.appendChild(canvas);
      btn.appendChild(label);
      btn.addEventListener('click', () => gotoPage(p));
      host.appendChild(btn);
      await page.render({ canvasContext: ctx, viewport }).promise;
      if (seq !== thumbSeq.current) return; // a newer render cleared the rail
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const gotoPage = (p: number) => {
    const host = containerRef.current;
    if (!host) return;
    const wrap = host.querySelector(`[data-page="${p}"]`);
    wrap?.scrollIntoView({ behavior: 'smooth', block: 'start' });
    setCur(p);
  };

  // Track which page is on top while scrolling.
  const onScroll = () => {
    const host = containerRef.current;
    const scr = scrollRef.current;
    if (!host || !scr) return;
    const wraps = Array.from(host.querySelectorAll<HTMLElement>('.office-pdf-pagewrap'));
    const top = scr.getBoundingClientRect().top + 60;
    let p = 1;
    for (const w of wraps) { if (w.getBoundingClientRect().top <= top) p = parseInt(w.dataset.page || '1', 10); else break; }
    setCur(p);
  };

  const runSearch = (q: string) => { setQuery(q); applyHighlights(q); };

  const jumpToMatch = (i: number) => {
    if (!matches.length) return;
    const idx = ((i % matches.length) + matches.length) % matches.length;
    setActiveMatch(idx);
    const m = matches[idx];
    const host = containerRef.current;
    host?.querySelector(`[data-page="${m.page}"]`)?.scrollIntoView({ behavior: 'smooth', block: 'center' });
    // Pulse the first highlight on that page.
    const hl = host?.querySelectorAll('.office-pdf-highlight');
    hl?.forEach((el) => el.classList.remove('is-active'));
    const target = host?.querySelector<HTMLElement>(`[data-page="${m.page}"] .office-pdf-highlight`);
    target?.classList.add('is-active');
  };

  const askAgent = async () => {
    const doc = docRef.current;
    if (!doc) return;
    let text = '';
    try {
      for (let p = 1; p <= doc.numPages; p++) {
        const items = textItemsRef.current.get(p);
        if (items) { text += items.map((it: any) => it.str).join(' ') + '\n\n'; }
        else {
          const page = await doc.getPage(p);
          const tc = await page.getTextContent();
          text += tc.items.map((it: any) => (typeof it?.str === 'string' ? it.str : '')).join(' ') + '\n\n';
        }
        if (text.length > MAX_TEXT_CHARS) { text = text.slice(0, MAX_TEXT_CHARS) + '\n…[truncated]'; break; }
      }
    } catch { /* extraction best-effort */ }
    pushToComposer(
      `Summarize this PDF and list the key points.\n\nDocument: ${pane.name}\nExtracted text:\n"""\n${text || '(no extractable text — likely a scanned image PDF)'}\n"""`,
    );
  };

  const openOther = async () => {
    try {
      const picked = await bridge.openFileDialog({ directory: false });
      if (picked) storeActions.openFileByPath(picked);
    } catch (e) { console.warn('open failed:', e); }
  };

  const openInViewer = () => { if (pane.path) bridge.openExternalUrl(getMediaUrl(pane.path)); };

  const printPdf = () => {
    if (!pane.path) return;
    storeActions.requestPrint({ kind: 'pdf', path: pane.path, title: pane.name });
  };

  const zoomSelectValue = fitWidth ? 'fit' : String(Math.round(zoom * 100));
  const onZoomSelect = (v: string) => {
    if (v === 'fit') { setFitWidth(true); return; }
    const n = parseInt(v, 10);
    if (Number.isFinite(n)) { setFitWidth(false); setZoom(Math.min(3, Math.max(0.5, n / 100))); }
  };

  const OutlineTree: React.FC<{ nodes: OutlineNode[]; depth?: number }> = ({ nodes, depth = 0 }) => (
    <>
      {nodes.map((n, i) => (
        <React.Fragment key={i}>
          <button
            type="button"
            className={`office-pdf-outline-item${n.page === cur ? ' is-active' : ''}`}
            style={{ paddingLeft: 8 + depth * 12 }}
            disabled={!n.page}
            title={n.page ? `Go to page ${n.page}` : 'No target'}
            onClick={() => n.page && gotoPage(n.page)}
          >
            {n.title}
          </button>
          {n.children.length > 0 && <OutlineTree nodes={n.children} depth={depth + 1} />}
        </React.Fragment>
      ))}
    </>
  );

  return (
    <div className="office-canvas">
      <div className="office-toolbar-row">
        <div className="office-format-bar">
          <button type="button" className={`office-icon-btn${sidebar ? ' is-active' : ''}`} title="Toggle sidebar" onClick={() => setSidebar(s => !s)}><Sidebar size={14} /></button>
          <span className="office-pdf-pagenav">
            <input
              className="office-pdf-pageinput"
              type="number" min={1} max={pages || 1} value={cur}
              onChange={(e) => gotoPage(Math.min(pages, Math.max(1, parseInt(e.target.value || '1', 10))))}
            />
            <span className="office-pdf-pagetotal">/ {pages}</span>
          </span>
          <button type="button" className="office-icon-btn" title="Zoom out" onClick={() => { setFitWidth(false); setZoom(z => Math.max(0.5, +(z - 0.2).toFixed(2))); }}><ZoomOut size={14} /></button>
          <OfficeSelect width={92} title="Zoom" value={zoomSelectValue} options={ZOOM_PRESETS} onChange={onZoomSelect} />
          <button type="button" className="office-icon-btn" title="Zoom in" onClick={() => { setFitWidth(false); setZoom(z => Math.min(3, +(z + 0.2).toFixed(2))); }}><ZoomIn size={14} /></button>
          <button type="button" className={`office-icon-btn${fitWidth ? ' is-active' : ''}`} title="Fit width" onClick={() => setFitWidth(f => !f)}><Maximize size={14} /></button>
          <button type="button" className="office-icon-btn" title="Rotate 90°" onClick={() => setRotate(r => (r + 90) % 360)}><RotateCw size={14} /></button>
        </div>
        <div className="office-chrome-actions">
          <button type="button" className="office-icon-btn office-chrome-icon" title="Open a file" aria-label="Open" onClick={openOther}>
            <FolderOpen size={15} />
          </button>
          <button type="button" className="office-icon-btn office-chrome-icon" title="Print via CUPS" aria-label="Print" onClick={printPdf}>
            <Printer size={15} />
          </button>
          <button type="button" className="office-icon-btn office-chrome-icon" title="Open in the system viewer" aria-label="Open externally" onClick={openInViewer}>
            <FileText size={15} />
          </button>
          <button type="button" className="office-btn office-btn-accent" onClick={() => void askAgent()}>
            <Sparkles size={13} /> Ask agent
          </button>
        </div>
      </div>
      <div className="office-pdf-body">
        {sidebar && (
          <div className="office-pdf-sidebar">
            <div className="office-pdf-tabs">
              <button type="button" className={`office-pdf-tab${sideTab === 'thumbs' ? ' is-active' : ''}`} onClick={() => setSideTab('thumbs')}><Sidebar size={12} /> Pages</button>
              <button type="button" className={`office-pdf-tab${sideTab === 'outline' ? ' is-active' : ''}`} onClick={() => setSideTab('outline')}><ListTree size={12} /> Outline</button>
              <button type="button" className={`office-pdf-tab${sideTab === 'search' ? ' is-active' : ''}`} onClick={() => { setSideTab('search'); setTimeout(() => searchInputRef.current?.focus(), 30); }}><Search size={12} /> Search</button>
            </div>
            {sideTab === 'thumbs' && <div className="office-pdf-thumbs" ref={thumbsRef} />}
            {sideTab === 'outline' && (
              <div className="office-pdf-outline">
                {outline.length === 0
                  ? <div className="office-pdf-outline-empty">No bookmarks in this PDF.</div>
                  : <OutlineTree nodes={outline} />}
              </div>
            )}
            {sideTab === 'search' && (
              <div className="office-pdf-search">
                <div className="office-pdf-search-box">
                  <Search size={13} />
                  <input
                    ref={searchInputRef}
                    className="office-pdf-search-input"
                    placeholder="Find in document…"
                    value={query}
                    onChange={(e) => runSearch(e.target.value)}
                    onKeyDown={(e) => {
                      if (e.key === 'Enter') { e.preventDefault(); jumpToMatch(e.shiftKey ? activeMatch - 1 : activeMatch + (matches.length ? 1 : 0)); }
                      else if (e.key === 'Escape') { setQuery(''); applyHighlights(''); }
                    }}
                  />
                  {query && <button type="button" className="office-pdf-search-clear" title="Clear" onClick={() => { setQuery(''); applyHighlights(''); }}><X size={12} /></button>}
                </div>
                <div className="office-pdf-search-meta">
                  <span>{query.trim() ? (matches.length ? `${matches.length} page${matches.length > 1 ? 's' : ''}` : 'No matches') : ' '}</span>
                  <span className="office-statusbar-spacer" />
                  <button type="button" className="office-icon-btn" disabled={!matches.length} title="Previous match" onClick={() => jumpToMatch(activeMatch - 1)}><ArrowUp size={13} /></button>
                  <button type="button" className="office-icon-btn" disabled={!matches.length} title="Next match" onClick={() => jumpToMatch(activeMatch + 1)}><ArrowDown size={13} /></button>
                </div>
                <div className="office-pdf-search-results">
                  {matches.map((m, i) => (
                    <button key={i} type="button" className={`office-pdf-search-item${i === activeMatch ? ' is-active' : ''}`} onClick={() => jumpToMatch(i)}>
                      <span className="office-pdf-search-pg">p.{m.page}</span>
                      <span className="office-pdf-search-snip">{m.snippet}</span>
                    </button>
                  ))}
                </div>
              </div>
            )}
          </div>
        )}
        <div className="office-pdf-scroll" ref={scrollRef} onScroll={onScroll}>
          {status === 'loading' && <div className="office-pdf-status">Loading PDF…</div>}
          {status === 'error' && (
            <div className="office-pdf-status office-pdf-error">
              <AlertTriangle size={16} /> Could not load this PDF.
            </div>
          )}
          {/* Imperative pdf.js page canvases mount here; kept free of React children
              so renderAll's innerHTML reset never clashes with the reconciler. */}
          <div className="office-pdf-pages-host" ref={containerRef} style={{ display: status === 'ready' ? 'flex' : 'none' }} />
        </div>
      </div>
    </div>
  );
};
