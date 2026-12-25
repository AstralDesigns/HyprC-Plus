import React, { useCallback, useEffect, useMemo, useState } from 'react';
import ReactMarkdown from 'react-markdown';
import remarkGfm from 'remark-gfm';
import { Plus, Trash2, Play, Square, Copy, ArrowUp, ArrowDown, Palette, ImagePlus, Type } from 'lucide-react';
import { storeActions, type FilePane } from '../../store';
import { bridge } from '../../bridge';
import { OfficeChrome, AgentEditBanner, OfficeSourceEditor } from './OfficeToolbar';
import { OfficeSelect } from './officeControls';
import { PPT_THEMES, getPptTheme, fetchBinary, arrayBufferToBase64, type PptTheme, type PptSlideImage } from './officeInterop';
import { useFontFamilies } from './systemFonts';

// ═══════════════════════════════════════════════════════════════════════════
//  PresentationCanvas.tsx — Impress-like slide canvas. The deck is plain
//  Markdown in pane.content, split into slides on a lone `---` separator line.
//  It offers the Impress affordances a deck editor has: a thumbnail rail with
//  add / duplicate / delete / reorder, a large normal-view stage for the current
//  slide with an inline Markdown editor, and a full-screen Present mode. Because
//  the model stays Markdown, the agent can add, reorder and rewrite slides
//  through the same text-diff flow as any other file; Save encodes it to .pptx.
// ═══════════════════════════════════════════════════════════════════════════

interface Props { pane: FilePane }

const SEP = '\n\n---\n\n';

function splitSlides(text: string): string[] {
  if (!text.trim()) return [''];
  return text.split(/\n\s*---\s*\n/).map(s => s.trim());
}

// Map an image path to a MIME type for the embedded data URL (falls back to png).
function mimeForPath(p: string): string {
  const ext = (p.split('.').pop() || '').toLowerCase();
  const map: Record<string, string> = {
    png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif',
    webp: 'image/webp', bmp: 'image/bmp', svg: 'image/svg+xml',
  };
  return map[ext] || 'image/png';
}

function joinSlides(slides: string[]): string {
  return slides.map(s => s.trim()).join(SEP) + '\n';
}

const hex = (h: string) => (h.startsWith('#') ? h : `#${h}`);

// react-markdown's default urlTransform drops `data:` URLs, which would blank our
// embedded images. Keep base64 image data URLs and mirror the default safe-protocol
// behaviour for everything else (relative / http(s) / mailto pass, javascript: blocked).
const mdUrlTransform = (url: string): string => {
  if (/^data:image\/(png|jpe?g|gif|webp|bmp);base64,[a-z0-9+/=]+$/i.test(url)) return url;
  const colon = url.indexOf(':');
  const slash = url.indexOf('/');
  if (colon === -1 || (slash !== -1 && colon > slash) || /^(https?|mailto|ircs?|xmpp)$/i.test(url.slice(0, colon))) return url;
  return '';
};

const SlideView: React.FC<{ md: string; theme: PptTheme; face: string; images?: PptSlideImage[] }> = ({ md, theme, face, images }) => (
  <div
    className={`office-slide-render${theme.accentBar ? ' has-accent' : ''}`}
    style={{
      background: hex(theme.bg),
      color: hex(theme.textColor),
      fontFamily: `${face}, sans-serif`,
      ['--slide-title' as any]: hex(theme.titleColor),
      ['--slide-accent' as any]: hex(theme.accentColor),
    } as React.CSSProperties}
  >
    <ReactMarkdown remarkPlugins={[remarkGfm]} urlTransform={mdUrlTransform}>{md}</ReactMarkdown>
    {images && images.length > 0 && (
      <div className="office-slide-images" aria-hidden>
        {images.map((im, i) => (
          <img
            key={i}
            className="office-slide-image"
            src={im.url}
            alt=""
            draggable={false}
            style={{ left: `${im.xPct}%`, top: `${im.yPct}%`, width: `${im.wPct}%`, height: `${im.hPct}%`, zIndex: 10 + im.z }}
          />
        ))}
      </div>
    )}
  </div>
);

export const PresentationCanvas: React.FC<Props> = ({ pane }) => {
  const slides = useMemo(() => splitSlides(pane.content || ''), [pane.content]);
  const slideImgs = pane.officeSlideRender;
  const [present, setPresent] = useState(false);
  const [idx, setIdx] = useState(0);
  const isSource = pane.officeMode === 'source';
  const theme = getPptTheme(pane.officeTheme);
  const { fonts, refresh: refreshFonts } = useFontFamilies();
  const face = pane.officeFont || theme.fontFace;

  const commit = useCallback((next: string[]) => {
    storeActions.updatePaneContent(pane.id, joinSlides(next));
  }, [pane.id]);

  const addSlide = () => { const n = slides.slice(); n.splice(idx + 1, 0, '## New slide\n\n- '); commit(n); setIdx(idx + 1); };
  const dupSlide = (i: number) => { const n = slides.slice(); n.splice(i + 1, 0, slides[i]); commit(n); setIdx(i + 1); };
  const delSlide = (i: number) => { if (slides.length <= 1) return; const n = slides.slice(); n.splice(i, 1); commit(n); setIdx(v => Math.max(0, Math.min(v, n.length - 1))); };
  const moveSlide = (i: number, dir: -1 | 1) => { const j = i + dir; if (j < 0 || j >= slides.length) return; const n = slides.slice(); [n[i], n[j]] = [n[j], n[i]]; commit(n); setIdx(j); };
  const editSlide = (i: number, val: string) => { const n = slides.slice(); n[i] = val; commit(n); };

  const safeIdx = Math.min(idx, slides.length - 1);

  // Embed a workspace image into the current slide as a markdown data URL; react-
  // markdown renders it live and exportPresentation turns it into addImage bytes.
  const insertImage = async () => {
    try {
      const picked = await bridge.openFileDialog({ directory: false });
      if (!picked) return;
      const buf = await fetchBinary(picked);
      const b64 = arrayBufferToBase64(buf);
      const mime = mimeForPath(picked);
      const name = picked.split('/').pop() || 'image';
      const next = `${(slides[safeIdx] || '').trimEnd()}\n\n![${name}](data:${mime};base64,${b64})\n`;
      editSlide(safeIdx, next);
    } catch (e) { console.warn('insert image failed:', e); }
  };

  // ── present-mode keyboard slideshow (←/→/Space/PageUp-Down/Home/End/Esc) ──────
  useEffect(() => {
    if (!present) return;
    const onKey = (e: KeyboardEvent) => {
      switch (e.key) {
        case 'ArrowRight': case 'ArrowDown': case ' ': case 'PageDown':
          e.preventDefault(); setIdx(i => Math.min(slides.length - 1, i + 1)); break;
        case 'ArrowLeft': case 'ArrowUp': case 'PageUp':
          e.preventDefault(); setIdx(i => Math.max(0, i - 1)); break;
        case 'Home': e.preventDefault(); setIdx(0); break;
        case 'End': e.preventDefault(); setIdx(slides.length - 1); break;
        case 'Escape': e.preventDefault(); setPresent(false); break;
      }
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [present, slides.length]);

  if (present) {
    return (
      <div className="office-canvas office-present">
        <div className="office-present-stage" onClick={() => setIdx(i => Math.min(slides.length - 1, i + 1))}>
          <SlideView md={slides[safeIdx] || ''} theme={theme} face={face} images={slideImgs?.[safeIdx]} />
        </div>
        <div className="office-present-bar">
          <button type="button" className="office-btn" onClick={() => setIdx(i => Math.max(0, i - 1))}>‹ Prev</button>
          <span className="office-present-count">{safeIdx + 1} / {slides.length}</span>
          <button type="button" className="office-btn" onClick={() => setIdx(i => Math.min(slides.length - 1, i + 1))}>Next ›</button>
          <button type="button" className="office-btn office-btn-accent" onClick={() => setPresent(false)}><Square size={12} /> Exit</button>
        </div>
      </div>
    );
  }

  const nav = !isSource && !pane.isReadOnly;

  return (
    <div className="office-canvas">
      <OfficeChrome pane={pane} kind="presentation">
        {!isSource && (
          <div className="office-tool-group">
            <button type="button" className="office-icon-btn" disabled={!nav} onMouseDown={(e) => { e.preventDefault(); nav && addSlide(); }}><Plus size={14} /> Slide</button>
            <button type="button" className="office-icon-btn" disabled={!nav} title="Duplicate slide" onMouseDown={(e) => { e.preventDefault(); nav && dupSlide(safeIdx); }}><Copy size={14} /></button>
            <button type="button" className="office-icon-btn" disabled={!nav || slides.length <= 1} title="Delete slide" onMouseDown={(e) => { e.preventDefault(); nav && delSlide(safeIdx); }}><Trash2 size={14} /></button>
            <button type="button" className="office-icon-btn" disabled={!nav || safeIdx === 0} title="Move slide up" onMouseDown={(e) => { e.preventDefault(); nav && moveSlide(safeIdx, -1); }}><ArrowUp size={14} /></button>
            <button type="button" className="office-icon-btn" disabled={!nav || safeIdx >= slides.length - 1} title="Move slide down" onMouseDown={(e) => { e.preventDefault(); nav && moveSlide(safeIdx, 1); }}><ArrowDown size={14} /></button>
            <button type="button" className="office-icon-btn" disabled={!nav} title="Insert image" onMouseDown={(e) => { e.preventDefault(); nav && void insertImage(); }}><ImagePlus size={14} /></button>
          </div>
        )}
        {!isSource && (
          <div className="office-tool-group">
            <OfficeSelect width={150} title="Slide theme (applies to preview, print and .pptx export)" icon={<Palette size={12} />}
              value={theme.id} placeholder="Theme"
              options={PPT_THEMES.map(t => ({ value: t.id, label: t.name, hint: `${t.fontFace}` }))}
              onChange={(v) => storeActions.setOfficeTheme(pane.id, v)} />
            <OfficeSelect width={130} title="Slide font (overrides the theme face; search installed system fonts)" icon={<Type size={12} />}
              searchable searchPlaceholder="Search fonts…" onOpen={refreshFonts}
              value={pane.officeFont || ''} placeholder={theme.fontFace}
              options={[{ value: '', label: `Theme default (${theme.fontFace})` }, ...fonts.map(f => ({ value: f, label: f }))]}
              onChange={(v) => storeActions.setOfficeFont(pane.id, v)} />
            <button type="button" className="office-icon-btn office-btn-accent" onMouseDown={(e) => { e.preventDefault(); setIdx(safeIdx); setPresent(true); }}><Play size={14} /> Present</button>
          </div>
        )}
      </OfficeChrome>
      <AgentEditBanner paneId={pane.id} path={pane.path} />
      {isSource ? (
        <OfficeSourceEditor pane={pane} language="markdown" />
      ) : (
        <div className="office-deck">
          <div className="office-slide-rail">
            {slides.map((s, i) => (
              <div key={i} className={`office-slide-thumb${i === safeIdx ? ' is-active' : ''}`} onClick={() => setIdx(i)}>
                <span className="office-slide-thumb-num">{i + 1}</span>
                <div className="office-slide-thumb-body"><SlideView md={s} theme={theme} face={face} images={slideImgs?.[i]} /></div>
              </div>
            ))}
          </div>
          <div className="office-deck-main">
            <div className="office-slide-stage"><SlideView md={slides[safeIdx] || ''} theme={theme} face={face} images={slideImgs?.[safeIdx]} /></div>
            {!pane.isReadOnly && (
              <textarea
                className="office-slide-editor"
                style={{ fontFamily: `${face}, ui-monospace, monospace` }}
                value={slides[safeIdx] || ''}
                spellCheck={false}
                placeholder={`Slide ${safeIdx + 1} content (Markdown)`}
                onChange={(e) => editSlide(safeIdx, e.target.value)}
              />
            )}
          </div>
        </div>
      )}
      {!isSource && (
        <div className="office-statusbar">
          <span className="office-status-tag">Slide {safeIdx + 1} of {slides.length}</span>
          <span className="office-statusbar-spacer" />
          <span>Markdown deck · saved as .pptx</span>
        </div>
      )}
    </div>
  );
};
