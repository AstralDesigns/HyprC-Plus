import React, { useCallback, useEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import {
  Bold, Italic, Underline, Strikethrough, Link2, Unlink, List, ListOrdered, Minus, Quote,
  AlignLeft, AlignCenter, AlignRight, AlignJustify, Indent, Outdent, Superscript, Subscript,
  Eraser, Undo2, Redo2, Palette, Highlighter, Heading1, Pilcrow, Type, Rows3, ImagePlus,
} from 'lucide-react';
import { storeActions, type FilePane } from '../../store';
import { bridge } from '../../bridge';
import { OfficeChrome, AgentEditBanner, OfficeSourceEditor } from './OfficeToolbar';
import { OfficeSelect } from './officeControls';
import { fetchBinary, arrayBufferToBase64 } from './officeInterop';
import { useFontFamilies } from './systemFonts';

// ═══════════════════════════════════════════════════════════════════════════
//  DocumentCanvas.tsx — a Writer-style rich-text canvas. The document body is
//  HTML (native to contentEditable, so editing is lossless) kept in pane.content
//  as the text master and persisted as a universal Word-HTML `.doc` on Save, so
//  it round-trips with Word / WPS / LibreOffice / Google Docs. It opens external
//  .docx via mammoth (see officeInterop). Content renders on neutral paper with
//  a horizontal ruler whose indent / first-line / right-margin markers live
//  OUTSIDE the page — exactly like Writer/Word — and are draggable to set the
//  caret paragraph's margins. The Material-You palette skins only the chrome.
//  The editor is uncontrolled: innerHTML is re-seeded only when the buffer
//  changes from OUTSIDE, guarded by a dirty flag so it never fights the caret.
//  "Source" flips to the raw HTML master the agent can diff. No native dialogs:
//  link insertion uses the in-app themed agent-dialog.
// ═══════════════════════════════════════════════════════════════════════════

interface Props { pane: FilePane }

const PX_PER_IN = 96; // css px per inch at 100%
const BLOCK_TAGS = /^(P|H1|H2|H3|H4|H5|H6|LI|BLOCKQUOTE|PRE|DIV)$/;

const TEXT_COLORS = [
  '#1a1a1a', '#7f7f7f', '#c00000', '#e36c09', '#eab308', '#2e7d32',
  '#1a5fb4', '#3f51b5', '#7b1fa2', '#d81b60', '#00838f', '#ffffff',
];
const HIGHLIGHT_COLORS = [
  'transparent', '#fff3a3', '#c8f7c5', '#c5e8ff', '#ffd6e7', '#e6d6ff', '#ffe0b3', '#d9d9d9',
];

function px(v: string): number {
  const n = parseFloat(v);
  return Number.isFinite(n) ? n : 0;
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

export const DocumentCanvas: React.FC<Props> = ({ pane }) => {
  const ref = useRef<HTMLDivElement>(null);
  const trackRef = useRef<HTMLDivElement>(null);
  const vTrackRef = useRef<HTMLDivElement>(null);
  // True while the user is typing locally, so the external-sync effect skips.
  const localEditRef = useRef(false);
  const isSource = pane.officeMode === 'source';
  const readOnly = !!pane.isReadOnly;

  // Ruler + status state.
  const [trackW, setTrackW] = useState(724);
  const [vTrackH, setVTrackH] = useState(1040);
  const [marks, setMarks] = useState({ left: 0, right: 0, first: 0, lh: 1.15 });
  // Ruler unit + page zoom are persisted per-pane (store) so they survive tab
  // switches and reloads instead of resetting. Setter shims keep the existing
  // `setUnit(u => ...)` / `setZoom(z => ...)` call sites working unchanged.
  const unit: 'cm' | 'in' = pane.officeRulerUnit ?? 'cm';
  const setUnit = useCallback((updater: 'cm' | 'in' | ((u: 'cm' | 'in') => 'cm' | 'in')) => {
    const next = typeof updater === 'function' ? updater(pane.officeRulerUnit ?? 'cm') : updater;
    storeActions.setOfficeViewSetting(pane.id, { officeRulerUnit: next });
  }, [pane.id, pane.officeRulerUnit]);
  // Page zoom (document magnification). Applied via CSS `zoom` on the frame so the
  // rulers and page scale together; marker drag deltas are divided by it to keep the
  // indent handles tracking the pointer at any zoom level.
  const zoom = pane.officeZoom ?? 1;
  const setZoom = useCallback((updater: number | ((z: number) => number)) => {
    const next = typeof updater === 'function' ? updater(pane.officeZoom ?? 1) : updater;
    storeActions.setOfficeViewSetting(pane.id, { officeZoom: Math.min(2, Math.max(0.5, Math.round(next * 100) / 100)) });
  }, [pane.id, pane.officeZoom]);
  // Controlled dropdown state (themed OfficeSelect mirrors the caret block).
  const [paraStyle, setParaStyle] = useState('P');
  const [fontName, setFontName] = useState('');
  const [fontSize, setFontSize] = useState('3');
  const [counts, setCounts] = useState({ words: 0, chars: 0 });
  // In-app link dialog (replaces window.prompt, which QtWebEngine renders natively).
  const [linkOpen, setLinkOpen] = useState(false);
  const [linkUrl, setLinkUrl] = useState('');
  const savedRangeRef = useRef<Range | null>(null);
  const fontRangeRef = useRef<Range | null>(null);
  const { fonts, refresh: refreshFonts } = useFontFamilies();

  // An imported .docx paints in its own body/heading typefaces + default colour so
  // a real report doesn't open in a generic sans. A font picked in the toolbar
  // (fontName) overrides the body face; the theme hint is display-only and never
  // touches the HTML master. Undefined for plain-text docs (no theme captured).
  const docThemeStyle = React.useMemo<React.CSSProperties | undefined>(() => {
    const dt = pane.officeDocTheme;
    if (!dt) return undefined;
    const s: Record<string, string> = {};
    if (!fontName && dt.fontFace) s.fontFamily = `${dt.fontFace}, serif`;
    if (dt.headingFont) s['--doc-heading-font'] = `${dt.headingFont}, sans-serif`;
    if (dt.textColor) s.color = dt.textColor;
    return Object.keys(s).length ? (s as React.CSSProperties) : undefined;
  }, [pane.officeDocTheme, fontName]);

  const recomputeCounts = useCallback(() => {
    const text = ref.current?.innerText || '';
    const words = text.trim() ? text.trim().split(/\s+/).length : 0;
    setCounts({ words, chars: text.replace(/\n/g, '').length });
  }, []);

  const findActiveBlock = (): HTMLElement | null => {
    const root = ref.current;
    const sel = window.getSelection();
    let node: Node | null = sel?.anchorNode ?? null;
    while (node && node !== root) {
      if (node.nodeType === 1 && BLOCK_TAGS.test((node as HTMLElement).tagName)) return node as HTMLElement;
      node = node.parentNode;
    }
    return null;
  };

  const syncMarks = useCallback(() => {
    const root = ref.current;
    const block = findActiveBlock();
    if (!root || !block || block === root) { setMarks({ left: 0, right: 0, first: 0, lh: 1.15 }); return; }
    const cs = window.getComputedStyle(block);
    const left = Math.max(0, px(cs.marginLeft));
    const right = Math.max(0, px(cs.marginRight));
    const firstRaw = cs.textIndent;
    const first = firstRaw && firstRaw !== 'normal' ? px(firstRaw) : 0;
    const rootLh = px(window.getComputedStyle(root).lineHeight) || 24;
    const lh = Math.min(3, Math.max(1, (px(cs.lineHeight) || rootLh) / (px(cs.fontSize) || 15)));
    setMarks({ left, right, first, lh: Math.round(lh * 100) / 100 });
  }, []);

  // Re-seed the DOM only when the store buffer changes out-of-band.
  useEffect(() => {
    const el = ref.current;
    if (el && !localEditRef.current && el.innerHTML !== pane.content) {
      el.innerHTML = pane.content || '';
      recomputeCounts();
    }
  }, [pane.content, recomputeCounts]);

  const onInput = () => { storeActions.updatePaneContent(pane.id, ref.current?.innerHTML ?? ''); recomputeCounts(); };

  const exec = useCallback((command: string, value?: string) => {
    ref.current?.focus();
    try { document.execCommand(command, false, value); } catch { /* unsupported */ }
    localEditRef.current = false;
    onInput();
    syncMarks();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pane.id, syncMarks]);

  // Font dropdown: capture the live selection when it opens (focusing the search
  // box blurs the editor), then restore it before applying so the face lands on
  // the intended run. styleWithCSS makes fontName emit a real font-family style.
  const openFontDropdown = () => {
    const sel = window.getSelection();
    fontRangeRef.current = sel && sel.rangeCount ? sel.getRangeAt(0).cloneRange() : null;
    refreshFonts();
  };
  const applyFontFamily = (family: string) => {
    const root = ref.current;
    if (!root) return;
    root.focus();
    const sel = window.getSelection();
    if (fontRangeRef.current && sel) { sel.removeAllRanges(); sel.addRange(fontRangeRef.current); }
    try {
      document.execCommand('styleWithCSS', false, 'true');
      document.execCommand('fontName', false, family);
    } catch { /* unsupported */ }
    setFontName(family);
    localEditRef.current = false;
    onInput();
  };

  // ── ruler: measure track width ──────────────────────────────────────────────
  useEffect(() => {
    const t = trackRef.current;
    if (t) setTrackW(t.clientWidth || trackW);
    const vt = vTrackRef.current;
    if (vt) setVTrackH(vt.clientHeight || vTrackH);
    if (typeof ResizeObserver === 'undefined') return;
    const ro = new ResizeObserver(() => {
      if (trackRef.current) setTrackW(trackRef.current.clientWidth);
      if (vTrackRef.current) setVTrackH(vTrackRef.current.clientHeight);
    });
    if (t) ro.observe(t);
    if (vt) ro.observe(vt);
    return () => ro.disconnect();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [isSource, readOnly]);

  useEffect(() => {
    if (isSource) return;
    const onSel = () => {
      const root = ref.current;
      const anchor = window.getSelection()?.anchorNode || null;
      if (root && anchor && root.contains(anchor)) syncMarks();
    };
    document.addEventListener('selectionchange', onSel);
    return () => document.removeEventListener('selectionchange', onSel);
  }, [isSource, syncMarks]);

  const applyBlockStyle = (key: 'marginLeft' | 'marginRight' | 'textIndent', valPx: number) => {
    const block = findActiveBlock();
    if (!block) return;
    block.style[key] = `${Math.round(valPx)}px`;
    localEditRef.current = false;
    onInput();
  };

  const setBlockLineHeight = (val: number) => {
    const block = findActiveBlock();
    const lh = Math.min(3, Math.max(1, val));
    if (block) { block.style.lineHeight = String(Math.round(lh * 100) / 100); localEditRef.current = false; onInput(); }
    setMarks(m => ({ ...m, lh: Math.round(lh * 100) / 100 }));
  };

  // ── ruler marker dragging ───────────────────────────────────────────────────
  const onMarkerDown = (marker: 'left' | 'right' | 'first') => (e: React.PointerEvent) => {
    if (readOnly) return;
    e.preventDefault();
    ref.current?.focus();
    const startX = e.clientX;
    const base = { ...marks };
    const move = (ev: PointerEvent) => {
      const dx = (ev.clientX - startX) / (zoom || 1);
      if (marker === 'left') {
        const nl = Math.min(Math.max(0, base.left + dx), trackW - base.right - 8);
        applyBlockStyle('marginLeft', nl); setMarks(m => ({ ...m, left: nl }));
      } else if (marker === 'right') {
        const nr = Math.min(Math.max(0, base.right - dx), trackW - base.left - 8);
        applyBlockStyle('marginRight', nr); setMarks(m => ({ ...m, right: nr }));
      } else {
        const abs = Math.min(Math.max(0, base.left + base.first + dx), trackW);
        const ni = abs - base.left;
        applyBlockStyle('textIndent', ni); setMarks(m => ({ ...m, first: ni }));
      }
    };
    const up = () => { window.removeEventListener('pointermove', move); window.removeEventListener('pointerup', up); };
    window.addEventListener('pointermove', move);
    window.addEventListener('pointerup', up);
  };

  // ── vertical line-spacing ruler drag ────────────────────────────────────────
  // Track maps lh 1.0 (top) → 3.0 (bottom); dragging sets the caret block's spacing.
  const onSpacingDrag = (e: React.PointerEvent) => {
    if (readOnly) return;
    e.preventDefault();
    ref.current?.focus();
    const track = vTrackRef.current;
    if (!track) return;
    const rect = track.getBoundingClientRect();
    const move = (ev: PointerEvent) => {
      const y = Math.min(Math.max(0, ev.clientY - rect.top), rect.height);
      setBlockLineHeight(1 + (y / (rect.height || 1)) * 2);
    };
    const up = () => { window.removeEventListener('pointermove', move); window.removeEventListener('pointerup', up); };
    window.addEventListener('pointermove', move);
    window.addEventListener('pointerup', up);
  };

  const openLink = () => {
    const sel = window.getSelection();
    savedRangeRef.current = sel && sel.rangeCount ? sel.getRangeAt(0).cloneRange() : null;
    setLinkUrl('');
    setLinkOpen(true);
  };

  const submitLink = () => {
    const url = linkUrl.trim();
    setLinkOpen(false);
    if (!url) return;
    const root = ref.current;
    if (!root) return;
    root.focus();
    const sel = window.getSelection();
    if (savedRangeRef.current && sel) { sel.removeAllRanges(); sel.addRange(savedRangeRef.current); }
    const collapsed = !sel || sel.isCollapsed;
    if (collapsed) {
      const safe = url.replace(/"/g, '&quot;');
      exec('insertHTML', `<a href="${safe}">${safe}</a>&nbsp;`);
    } else {
      exec('createLink', url);
    }
  };

  const formatBlock = (tag: string) => exec('formatBlock', tag);

  // Embed an image from the workspace as a self-contained data URL (the .doc shell
  // stays portable). Uses the themed WorkspaceFileDialog popup, never a native dialog.
  const insertImage = async () => {
    if (readOnly) return;
    try {
      const picked = await bridge.openFileDialog({ directory: false });
      if (!picked) return;
      const buf = await fetchBinary(picked);
      const b64 = arrayBufferToBase64(buf);
      const mime = mimeForPath(picked);
      const name = (picked.split('/').pop() || 'image').replace(/"/g, '&quot;');
      ref.current?.focus();
      exec('insertHTML', `<img src="data:${mime};base64,${b64}" alt="${name}" style="max-width:100%;height:auto">`);
    } catch (e) { console.warn('insert image failed:', e); }
  };

  // ── expanded, application-style command bar (grouped like Writer) ───────────
  const toolbar: React.ReactNode = isSource ? null : (
    <>
      <div className="office-tool-group">
        <button type="button" className="office-icon-btn" title="Undo (Ctrl+Z)" onMouseDown={(e) => { e.preventDefault(); exec('undo'); }}><Undo2 size={14} /></button>
        <button type="button" className="office-icon-btn" title="Redo (Ctrl+Y)" onMouseDown={(e) => { e.preventDefault(); exec('redo'); }}><Redo2 size={14} /></button>
      </div>
      <div className="office-tool-group">
        <OfficeSelect width={116} title="Paragraph style" value={paraStyle} placeholder="Paragraph"
          options={[
            { value: 'P', label: 'Paragraph' }, { value: 'H1', label: 'Heading 1' },
            { value: 'H2', label: 'Heading 2' }, { value: 'H3', label: 'Heading 3' },
            { value: 'BLOCKQUOTE', label: 'Quote' }, { value: 'PRE', label: 'Preformatted' },
          ]}
          onChange={(v) => { setParaStyle(v); formatBlock(v); }} />
        <OfficeSelect width={120} title="Font (search installed system fonts)" value={fontName} placeholder="Font" icon={<Type size={12} />}
          searchable searchPlaceholder="Search fonts…" onOpen={openFontDropdown}
          options={fonts.map((f) => ({ value: f, label: f }))}
          onChange={applyFontFamily} />
        <OfficeSelect width={82} title="Font size" value={fontSize} placeholder="Size"
          options={[
            { value: '1', label: 'Tiny' }, { value: '2', label: 'Small' }, { value: '3', label: 'Regular' },
            { value: '4', label: 'Medium' }, { value: '5', label: 'Large' }, { value: '6', label: 'X-Large' }, { value: '7', label: 'Huge' },
          ]}
          onChange={(v) => { setFontSize(v); exec('fontSize', v); }} />
      </div>
      <div className="office-tool-group">
        <button type="button" className="office-icon-btn" title="Bold (Ctrl+B)" onMouseDown={(e) => { e.preventDefault(); exec('bold'); }}><Bold size={14} /></button>
        <button type="button" className="office-icon-btn" title="Italic (Ctrl+I)" onMouseDown={(e) => { e.preventDefault(); exec('italic'); }}><Italic size={14} /></button>
        <button type="button" className="office-icon-btn" title="Underline (Ctrl+U)" onMouseDown={(e) => { e.preventDefault(); exec('underline'); }}><Underline size={14} /></button>
        <button type="button" className="office-icon-btn" title="Strikethrough" onMouseDown={(e) => { e.preventDefault(); exec('strikeThrough'); }}><Strikethrough size={14} /></button>
        <button type="button" className="office-icon-btn" title="Superscript" onMouseDown={(e) => { e.preventDefault(); exec('superscript'); }}><Superscript size={14} /></button>
        <button type="button" className="office-icon-btn" title="Subscript" onMouseDown={(e) => { e.preventDefault(); exec('subscript'); }}><Subscript size={14} /></button>
      </div>
      <div className="office-tool-group">
        <OfficeSelect width={128} title="Line spacing" icon={<Rows3 size={12} />} value={String(marks.lh)} placeholder="Spacing"
          options={[
            { value: '1', label: 'Single (1.0)' }, { value: '1.15', label: '1.15' },
            { value: '1.5', label: '1.5' }, { value: '2', label: 'Double (2.0)' },
            { value: '2.5', label: '2.5' }, { value: '3', label: 'Triple (3.0)' },
          ]}
          onChange={(v) => { const n = parseFloat(v); if (Number.isFinite(n)) setBlockLineHeight(n); }} />
      </div>
      <div className="office-tool-group">
        <OfficeSwatches title="Text color" icon={<Palette size={14} />} colors={TEXT_COLORS} onPick={(c) => exec('foreColor', c)} />
        <OfficeSwatches title="Highlight" icon={<Highlighter size={14} />} colors={HIGHLIGHT_COLORS} onPick={(c) => exec('hiliteColor', c)} />
      </div>
      <div className="office-tool-group">
        <button type="button" className="office-icon-btn" title="Align left" onMouseDown={(e) => { e.preventDefault(); exec('justifyLeft'); }}><AlignLeft size={14} /></button>
        <button type="button" className="office-icon-btn" title="Center" onMouseDown={(e) => { e.preventDefault(); exec('justifyCenter'); }}><AlignCenter size={14} /></button>
        <button type="button" className="office-icon-btn" title="Align right" onMouseDown={(e) => { e.preventDefault(); exec('justifyRight'); }}><AlignRight size={14} /></button>
        <button type="button" className="office-icon-btn" title="Justify" onMouseDown={(e) => { e.preventDefault(); exec('justifyFull'); }}><AlignJustify size={14} /></button>
        <button type="button" className="office-icon-btn" title="Bulleted list" onMouseDown={(e) => { e.preventDefault(); exec('insertUnorderedList'); }}><List size={14} /></button>
        <button type="button" className="office-icon-btn" title="Numbered list" onMouseDown={(e) => { e.preventDefault(); exec('insertOrderedList'); }}><ListOrdered size={14} /></button>
        <button type="button" className="office-icon-btn" title="Increase indent" onMouseDown={(e) => { e.preventDefault(); exec('indent'); }}><Indent size={14} /></button>
        <button type="button" className="office-icon-btn" title="Decrease indent" onMouseDown={(e) => { e.preventDefault(); exec('outdent'); }}><Outdent size={14} /></button>
      </div>
      <div className="office-tool-group">
        <button type="button" className="office-icon-btn" title="Heading" onMouseDown={(e) => { e.preventDefault(); formatBlock('H1'); }}><Heading1 size={14} /></button>
        <button type="button" className="office-icon-btn" title="Quote block" onMouseDown={(e) => { e.preventDefault(); formatBlock('BLOCKQUOTE'); }}><Quote size={14} /></button>
        <button type="button" className="office-icon-btn" title="Divider" onMouseDown={(e) => { e.preventDefault(); exec('insertHorizontalRule'); }}><Minus size={14} /></button>
        <button type="button" className="office-icon-btn" title="Insert image" onMouseDown={(e) => { e.preventDefault(); void insertImage(); }}><ImagePlus size={14} /></button>
        <button type="button" className="office-icon-btn" title="Insert link" onMouseDown={(e) => { e.preventDefault(); openLink(); }}><Link2 size={14} /></button>
        <button type="button" className="office-icon-btn" title="Remove link" onMouseDown={(e) => { e.preventDefault(); exec('unlink'); }}><Unlink size={14} /></button>
        <button type="button" className="office-icon-btn" title="Clear formatting" onMouseDown={(e) => { e.preventDefault(); exec('removeFormat'); }}><Eraser size={14} /></button>
      </div>
    </>
  );

  const leftX = marks.left;
  const firstX = Math.max(0, marks.left + marks.first);
  const rightX = trackW - marks.right;
  const ticks = buildTicks(trackW, unit);
  // Vertical line-spacing ruler: lh 1.0 (top) → 3.0 (bottom).
  const vh = vTrackH || 1040;
  const vKnobY = Math.min(vh, Math.max(0, ((marks.lh - 1) / 2) * vh));
  const vTicks = [1, 1.5, 2, 2.5, 3].map((v) => ({ v, y: ((v - 1) / 2) * vh }));

  return (
    <div className="office-canvas">
      <OfficeChrome pane={pane} kind="document">{toolbar}</OfficeChrome>
      <AgentEditBanner paneId={pane.id} path={pane.path} />
      {isSource ? (
        <OfficeSourceEditor pane={pane} language="html" />
      ) : (
        <>
          <div className="office-doc-scroll">
            <div className="office-doc-frame" style={{ zoom }}>
              {!readOnly && (
                <div className="office-doc-ruler-v" title="Line spacing — drag the knob to adjust the current paragraph (1.0× single → 3.0× triple)">
                  <div className="office-doc-ruler-v-cap" title="Line spacing"><Rows3 size={11} /></div>
                  <div className="office-doc-ruler-v-track" ref={vTrackRef} onPointerDown={onSpacingDrag}>
                    {vTicks.map((t, i) => (
                      <span key={i} className="office-ruler-v-tick" style={{ top: t.y }}>
                        <span className="office-ruler-v-label">{t.v.toFixed(1)}×</span>
                      </span>
                    ))}
                    <span className="office-ruler-v-fill" style={{ height: vKnobY }} />
                    <span className="office-ruler-v-bubble" style={{ top: vKnobY }}>{marks.lh.toFixed(2)}×</span>
                    <button type="button" className="office-ruler-v-knob" style={{ top: vKnobY }}
                      title={`Line spacing ${marks.lh.toFixed(2)}×`} onPointerDown={onSpacingDrag} />
                  </div>
                </div>
              )}
              <div className="office-doc-column">
                {!readOnly && (
                  <div className="office-doc-ruler">
                    <div className="office-doc-ruler-head">
                      <button type="button" className="office-unit-btn" title="Toggle ruler units" onClick={() => setUnit(u => u === 'cm' ? 'in' : 'cm')}>{unit}</button>
                    </div>
                    <div className="office-doc-ruler-track" ref={trackRef}>
                      {ticks.map((t, i) => (
                        <span key={i} className={`office-ruler-tick${t.major ? ' major' : ''}`} style={{ left: t.pos }}>
                          {t.major ? t.label : ''}
                        </span>
                      ))}
                      <span className="office-ruler-shade" style={{ left: 0, width: leftX }} />
                      <span className="office-ruler-shade" style={{ left: rightX, right: 0 }} />
                      <button type="button" className="office-ruler-marker left" style={{ left: leftX }} title="Left indent" onPointerDown={onMarkerDown('left')} />
                      <button type="button" className="office-ruler-marker first" style={{ left: firstX }} title="First-line indent" onPointerDown={onMarkerDown('first')} />
                      <button type="button" className="office-ruler-marker right" style={{ left: rightX }} title="Right indent" onPointerDown={onMarkerDown('right')} />
                    </div>
                  </div>
                )}
                <div
                  ref={ref}
                  className="office-doc-page"
                  contentEditable={!readOnly}
                  suppressContentEditableWarning
                  spellCheck
                  style={docThemeStyle}
                  onFocus={() => { localEditRef.current = true; }}
                  onBlur={() => { localEditRef.current = false; onInput(); }}
                  onInput={onInput}
                  onKeyUp={syncMarks}
                  onMouseUp={syncMarks}
                />
              </div>
            </div>
          </div>
        </>
      )}
      <div className="office-statusbar">
        <span>{counts.words} words</span>
        <span className="office-status-sep">·</span>
        <span>{counts.chars} characters</span>
        <span className="office-statusbar-spacer" />
        {!isSource && (
          <div className="office-zoom" role="group" aria-label="Page zoom">
            <button type="button" className="office-zoom-btn" title="Zoom out" onClick={() => setZoom(z => Math.max(0.5, Math.round((z - 0.1) * 100) / 100))}>−</button>
            <button type="button" className="office-zoom-pct" title="Reset zoom to 100%" onClick={() => setZoom(1)}>{Math.round(zoom * 100)}%</button>
            <button type="button" className="office-zoom-btn" title="Zoom in" onClick={() => setZoom(z => Math.min(2, Math.round((z + 0.1) * 100) / 100))}>+</button>
          </div>
        )}
        <span className="office-status-tag">{pane.name}</span>
      </div>
      {linkOpen && createPortal(
        <div className="agent-dialog-overlay" onPointerDown={() => setLinkOpen(false)}>
          <div className="agent-dialog" onPointerDown={(e) => e.stopPropagation()}>
            <div className="agent-dialog-title">Insert link</div>
            <div className="agent-dialog-body">
              <input
                autoFocus
                className="agent-dialog-input"
                placeholder="https://example.com"
                value={linkUrl}
                spellCheck={false}
                onChange={(e) => setLinkUrl(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === 'Enter') { e.preventDefault(); submitLink(); }
                  else if (e.key === 'Escape') { e.preventDefault(); setLinkOpen(false); }
                }}
              />
              <span className="agent-dialog-hint">The link wraps the current selection, or is inserted at the caret.</span>
            </div>
            <div className="agent-dialog-actions">
              <button type="button" className="agent-dialog-btn" onClick={() => setLinkOpen(false)}>Cancel</button>
              <button type="button" className="agent-dialog-btn" disabled={!linkUrl.trim()} onClick={submitLink}>Insert</button>
            </div>
          </div>
        </div>,
        document.body,
      )}
    </div>
  );
};

// Build ruler tick positions/labels for the track width in the chosen unit.
function buildTicks(trackW: number, unit: 'cm' | 'in') {
  const per = unit === 'in' ? PX_PER_IN : PX_PER_IN / 2.54;
  const out: { pos: number; major: boolean; label: string }[] = [];
  let i = 0;
  for (let x = 0; x <= trackW; x += per / 4) {
    const major = i % 4 === 0;
    out.push({ pos: x, major, label: major ? String(i / 4) : '' });
    i++;
  }
  return out;
}

// Color-swatch popover (keeps every choice in-app — never a native color dialog).
const OfficeSwatches: React.FC<{ title: string; icon: React.ReactNode; colors: string[]; onPick: (c: string) => void }> = ({ title, icon, colors, onPick }) => {
  const [open, setOpen] = useState(false);
  const wrapRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const onDoc = (e: MouseEvent) => { if (wrapRef.current && !wrapRef.current.contains(e.target as Node)) setOpen(false); };
    document.addEventListener('mousedown', onDoc);
    return () => document.removeEventListener('mousedown', onDoc);
  }, [open]);
  return (
    <div className="office-swatch-wrap" ref={wrapRef}>
      <button type="button" className="office-icon-btn" title={title} onMouseDown={(e) => { e.preventDefault(); setOpen(o => !o); }}>{icon}</button>
      {open && (
        <div className="office-swatch-pop">
          {colors.map((c, i) => (
            <button key={i} type="button" className="office-swatch" title={c === 'transparent' ? 'None' : c}
              style={{ background: c === 'transparent' ? 'repeating-linear-gradient(45deg,#888 0 4px,#ccc 4px 8px)' : c }}
              onMouseDown={(e) => { e.preventDefault(); setOpen(false); onPick(c); }} />
          ))}
        </div>
      )}
    </div>
  );
};
