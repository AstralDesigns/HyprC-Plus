import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Plus, Trash2, Bold, Italic, AlignLeft, AlignCenter, AlignRight, Hash, X } from 'lucide-react';
import { storeActions, type FilePane } from '../../store';
import { OfficeChrome, AgentEditBanner, OfficeSourceEditor } from './OfficeToolbar';
import { OfficeSelect } from './officeControls';
import { parseCSV, serializeCSV, colLabel, displayValue, rawValue } from './csvGrid';
import { parseSheets, serializeSheets } from './officeInterop';

// ═══════════════════════════════════════════════════════════════════════════
//  SpreadsheetCanvas.tsx — Calc-like grid over a CSV buffer. The model is the
//  raw CSV text in pane.content; a cell whose text starts with '=' is a formula
//  (evaluated by csvGrid at render time), so what you persist is exactly what
//  the agent sees and edits. It offers the Calc affordances a spreadsheet user
//  expects: a Name Box, an editable Formula Bar, keyboard navigation, drag or
//  Shift-select rectangular ranges with live Sum/Avg/Min/Max/Count in the status
//  bar, resizable columns, and a themed number-format picker. Formatting (bold /
//  italic / align / number format) is a view-only aid — CSV carries no styles,
//  so it is intentionally not written to disk.
// ═══════════════════════════════════════════════════════════════════════════

interface Props { pane: FilePane }

const MIN_COLS = 3;
const MIN_ROWS = 1;
const DEFAULT_COL_W = 132;
const ROWHEAD_W = 52;

const NUM_FORMATS = [
  { value: 'general', label: 'General' },
  { value: 'number', label: 'Number (1,234.56)' },
  { value: 'int', label: 'Integer (1,235)' },
  { value: 'dec2', label: '2 decimals (1234.56)' },
  { value: 'currency', label: 'Currency ($1,234.56)' },
  { value: 'percent', label: 'Percent (12.35%)' },
  { value: 'sci', label: 'Scientific (1.23e+3)' },
];

function formatNumber(value: string, fmt: string): string {
  if (!fmt || fmt === 'general') return value;
  const n = typeof value === 'number' ? value : parseFloat(String(value).replace(/,/g, ''));
  if (!Number.isFinite(n)) return value;
  switch (fmt) {
    case 'number': return n.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
    case 'int': return n.toLocaleString(undefined, { maximumFractionDigits: 0 });
    case 'dec2': return n.toFixed(2);
    case 'currency': return n.toLocaleString(undefined, { style: 'currency', currency: 'USD' });
    case 'percent': return `${(n * 100).toLocaleString(undefined, { maximumFractionDigits: 2 })}%`;
    case 'sci': return n.toExponential(2);
    default: return value;
  }
}

const round4 = (n: number) => Math.round(n * 1e4) / 1e4;

export const SpreadsheetCanvas: React.FC<Props> = ({ pane }) => {
  // The master may hold several sheets; a lone sheet is plain CSV, extras are
  // delimited by `=== SHEET: Name ===`. All grid edits operate on the active sheet.
  const sheets = useMemo(() => parseSheets(pane.content || ''), [pane.content]);
  // Active sheet tab is persisted per-pane so re-opening the file lands where
  // the user left it. Shim keeps `setActive(n)` and `setActive(i => ...)` sites.
  const active = Math.min(pane.officeSheetActive ?? 0, Math.max(0, sheets.length - 1));
  const setActive = useCallback((updater: number | ((i: number) => number)) => {
    const cur = Math.min(pane.officeSheetActive ?? 0, Math.max(0, sheets.length - 1));
    const next = typeof updater === 'function' ? updater(cur) : updater;
    storeActions.setOfficeViewSetting(pane.id, { officeSheetActive: next });
  }, [pane.id, pane.officeSheetActive, sheets.length]);
  const safeActive = Math.min(active, sheets.length - 1);
  const rows = useMemo(() => parseCSV(sheets[safeActive]?.csv || ''), [sheets, safeActive]);
  const colCount = Math.max(MIN_COLS, ...rows.map(r => r.length));
  const rowCount = Math.max(MIN_ROWS, rows.length);
  // Display-only geometry from a binary .xlsx import (absent for native CSV):
  // merged rectangles, real column widths / row heights, and cell-anchored images.
  const srender = pane.officeSheetRender?.[sheets[safeActive]?.name];
  // Map every cell to how it participates in a merge: 'anchor' draws the cell
  // with a span, 'covered' cells are skipped (their content lives in the anchor).
  const mergeAt = useMemo(() => {
    const m = new Map<string, 'anchor' | 'covered'>();
    const span = new Map<string, { rs: number; cs: number }>();
    for (const g of srender?.merges || []) {
      m.set(`${g.r},${g.c}`, 'anchor');
      span.set(`${g.r},${g.c}`, { rs: g.rs, cs: g.cs });
      for (let r = g.r; r < g.r + g.rs; r++) for (let c = g.c; c < g.c + g.cs; c++) {
        if (r === g.r && c === g.c) continue;
        m.set(`${r},${c}`, 'covered');
      }
    }
    return { kind: m, span };
  }, [srender]);
  const [editing, setEditing] = useState<{ r: number; c: number } | null>(null);
  const [sel, setSel] = useState<{ r: number; c: number }>({ r: 0, c: 0 });
  const [anchor, setAnchor] = useState<{ r: number; c: number }>({ r: 0, c: 0 });
  const [fmt, setFmt] = useState<{ bold: boolean; italic: boolean; align: 'left' | 'center' | 'right' }>({ bold: false, italic: false, align: 'left' });
  const [numFmt, setNumFmt] = useState<Record<string, string>>({});
  const [colWidths, setColWidths] = useState<Record<string, number>>({});
  const [nameInput, setNameInput] = useState<string | null>(null);
  const [renaming, setRenaming] = useState<number | null>(null);
  const [renameVal, setRenameVal] = useState('');
  // Grid magnification (Calc-style). Applied via CSS `zoom` on the table; column-resize
  // deltas are divided by it so a drag tracks the pointer at any zoom level.
  // Persisted per-pane so it survives tab switches and reloads.
  const zoom = pane.officeZoom ?? 1;
  const setZoom = useCallback((updater: number | ((z: number) => number)) => {
    const next = typeof updater === 'function' ? updater(pane.officeZoom ?? 1) : updater;
    storeActions.setOfficeViewSetting(pane.id, { officeZoom: Math.min(2, Math.max(0.5, Math.round(next * 100) / 100)) });
  }, [pane.id, pane.officeZoom]);
  const scrollRef = useRef<HTMLDivElement>(null);
  const isSource = pane.officeMode === 'source';

  // Reset transient selection when the active sheet changes (formats are keyed per sheet).
  useEffect(() => { setSel({ r: 0, c: 0 }); setAnchor({ r: 0, c: 0 }); setEditing(null); }, [safeActive]);

  const commit = useCallback((next: string[][]) => {
    const ns = sheets.map((s, i) => (i === safeActive ? { ...s, csv: serializeCSV(next) } : s));
    storeActions.updatePaneContent(pane.id, serializeSheets(ns));
  }, [pane.id, sheets, safeActive]);

  const writeSheets = useCallback((ns: { name: string; csv: string }[]) => {
    storeActions.updatePaneContent(pane.id, serializeSheets(ns));
  }, [pane.id]);

  const addSheet = () => {
    const ns = sheets.slice();
    ns.splice(safeActive + 1, 0, { name: `Sheet${ns.length + 1}`, csv: '' });
    writeSheets(ns); setActive(safeActive + 1);
  };
  const deleteSheet = (i: number) => {
    if (sheets.length <= 1) return;
    const ns = sheets.slice(); ns.splice(i, 1);
    writeSheets(ns); setActive(a => Math.max(0, Math.min(a > i ? a - 1 : a, ns.length - 1)));
  };
  const startRename = (i: number, name: string) => { setRenaming(i); setRenameVal(name); };
  const commitRename = (i: number) => {
    const name = renameVal.trim() || sheets[i].name;
    writeSheets(sheets.map((s, k) => (k === i ? { ...s, name } : s)));
    setRenaming(null);
  };

  const setCell = (r: number, c: number, value: string) => {
    const next = rows.map(row => row.slice());
    while (next.length <= r) next.push([]);
    while (next[r].length <= c) next[r].push('');
    next[r][c] = value;
    commit(next);
  };

  const addRow = () => commit([...rows.map(r => r.slice()), []]);
  const addCol = () => commit(rows.map(r => { const n = r.slice(); while (n.length < colCount) n.push(''); n.push(''); return n; }));
  // Insert at a specific header position (rows/columns normalize to colCount first
  // so the splice index is always valid), mirroring the existing delete-at-index.
  const insertCol = (c: number) => commit(rows.map(r => { const n = r.slice(); while (n.length < colCount) n.push(''); n.splice(c, 0, ''); return n; }));
  const insertRow = (r: number) => { const n = rows.map(x => x.slice()); n.splice(r, 0, []); commit(n); };
  const delRow = (r: number) => { const n = rows.map(x => x.slice()); n.splice(r, 1); commit(n.length ? n : [[]]); setSel(s => ({ ...s, r: Math.max(0, s.r - 1) })); setAnchor(a => ({ ...a, r: Math.max(0, a.r - 1) })); };
  const delCol = (c: number) => { commit(rows.map(r => { const n = r.slice(); n.splice(c, 1); return n; })); setSel(s => ({ ...s, c: Math.max(0, s.c - 1) })); setAnchor(a => ({ ...a, c: Math.max(0, a.c - 1) })); };

  const select = (r: number, c: number, extend = false) => {
    setEditing(null);
    if (extend) setSel({ r, c });
    else { setSel({ r, c }); setAnchor({ r, c }); }
  };
  const navigate = (dr: number, dc: number, extend = false) => {
    setEditing(null);
    if (!extend) setAnchor(sel);
    setSel(s => ({ r: Math.min(rowCount - 1, Math.max(0, s.r + dr)), c: Math.min(colCount - 1, Math.max(0, s.c + dc)) }));
  };

  const selRaw = rows[sel.r]?.[sel.c] ?? '';
  const selKey = `${safeActive},${sel.r},${sel.c}`;
  const selNumFmt = numFmt[selKey] || 'general';

  // Normalized rectangular selection, used for range stats + on-cell highlighting.
  const range = useMemo(() => ({
    r0: Math.min(anchor.r, sel.r), r1: Math.max(anchor.r, sel.r),
    c0: Math.min(anchor.c, sel.c), c1: Math.max(anchor.c, sel.c),
  }), [anchor, sel]);
  const inRange = (r: number, c: number) => r >= range.r0 && r <= range.r1 && c >= range.c0 && c <= range.c1;
  const rangeSingle = range.r0 === range.r1 && range.c0 === range.c1;

  // Aggregate the selected rectangular range's numeric cells (Calc-style status bar).
  const stats = useMemo(() => {
    const nums: number[] = [];
    let cells = 0;
    for (let r = range.r0; r <= range.r1; r++) {
      for (let c = range.c0; c <= range.c1; c++) {
        cells++;
        const v = rawValue(rows, r, c);
        const n = typeof v === 'number' ? v : parseFloat(String(v));
        if (Number.isFinite(n) && String(v).trim() !== '') nums.push(n);
      }
    }
    const sum = nums.reduce((a, b) => a + b, 0);
    return {
      cells, count: nums.length, sum,
      avg: nums.length ? sum / nums.length : 0,
      min: nums.length ? Math.min(...nums) : 0,
      max: nums.length ? Math.max(...nums) : 0,
    };
  }, [rows, range]);

  const onGridKeyDown = (e: React.KeyboardEvent) => {
    if (editing) return;
    const ex = e.shiftKey;
    switch (e.key) {
      case 'ArrowUp': e.preventDefault(); navigate(-1, 0, ex); break;
      case 'ArrowDown': e.preventDefault(); navigate(1, 0, ex); break;
      case 'ArrowLeft': e.preventDefault(); navigate(0, -1, ex); break;
      case 'ArrowRight': case 'Tab': e.preventDefault(); navigate(0, e.shiftKey ? -1 : 1, false); break;
      case 'Enter': e.preventDefault(); if (!pane.isReadOnly) setEditing(sel); break;
      case 'F2': e.preventDefault(); if (!pane.isReadOnly) setEditing(sel); break;
      case 'Delete': case 'Backspace':
        if (!pane.isReadOnly) {
          e.preventDefault();
          if (rangeSingle) { if (selRaw) setCell(sel.r, sel.c, ''); }
          else { for (let r = range.r0; r <= range.r1; r++) for (let c = range.c0; c <= range.c1; c++) setCell(r, c, ''); }
        }
        break;
      default:
        if (!pane.isReadOnly && e.key.length === 1 && !e.ctrlKey && !e.metaKey && !e.altKey) {
          select(sel.r, sel.c, false);
          setEditing(sel); setCell(sel.r, sel.c, e.key);
        }
    }
  };

  const jumpToName = (label: string) => {
    const m = /^([A-Za-z]+)(\d+)$/.exec(label.trim());
    if (!m) return;
    let c = 0;
    for (const ch of m[1].toUpperCase()) c = c * 26 + (ch.charCodeAt(0) - 64);
    const t = { r: Math.min(rowCount - 1, Math.max(0, parseInt(m[2], 10) - 1)), c: Math.min(colCount - 1, Math.max(0, c - 1)) };
    setSel(t); setAnchor(t);
  };

  // ── themed column resize ─────────────────────────────────────────────────────
  const startColResize = (c: number) => (e: React.PointerEvent) => {
    e.preventDefault();
    e.stopPropagation();
    const startX = e.clientX;
    const base = colWidths[`${safeActive}:${c}`] ?? DEFAULT_COL_W;
    const move = (ev: PointerEvent) => setColWidths(w => ({ ...w, [`${safeActive}:${c}`]: Math.max(48, Math.round(base + (ev.clientX - startX) / (zoom || 1))) }));
    const up = () => { window.removeEventListener('pointermove', move); window.removeEventListener('pointerup', up); };
    window.addEventListener('pointermove', move);
    window.addEventListener('pointerup', up);
  };

  // Column width: a manual resize wins, then the workbook's stored width, then
  // the default. Row height / image geometry fall back to the CSS cell box (26px).
  const fileColW = (c: number) => { const w = srender?.colW?.[c]; return w && w > 0 ? w : undefined; };
  const rowPx = (r: number) => { const h = srender?.rowH?.[r]; return h && h > 0 ? h : undefined; };
  const colW = (c: number) => colWidths[`${safeActive}:${c}`] ?? fileColW(c) ?? DEFAULT_COL_W;
  const HEAD_H = 25; // header row height (matches .office-sheet-colhead)
  const ROW_H = 26;  // default row height (matches .office-sheet-cell)
  const EMU_PER_PX = 9525;
  const colLeftPx = (c: number) => { let x = ROWHEAD_W; for (let i = 0; i < c; i++) x += colW(i); return x; };
  const rowTopPx = (r: number) => { let y = HEAD_H; for (let i = 0; i < r; i++) y += (rowPx(i) ?? ROW_H); return y; };
  const imageOverlays = (srender?.images || []).map((im) => {
    const left = colLeftPx(im.fromC) + im.fromCoff / EMU_PER_PX;
    const top = rowTopPx(im.fromR) + im.fromRoff / EMU_PER_PX;
    const right = colLeftPx(im.toC) + im.toCoff / EMU_PER_PX;
    const bottom = rowTopPx(im.toR) + im.toRoff / EMU_PER_PX;
    return { url: im.url, left, top, width: Math.max(24, right - left), height: Math.max(24, bottom - top) };
  });

  return (
    <div className="office-canvas">
      <OfficeChrome pane={pane} kind="spreadsheet">
        {!isSource && !pane.isReadOnly && (
          <>
            <div className="office-tool-group">
              <button type="button" className={`office-icon-btn${fmt.bold ? ' is-active' : ''}`} title="Bold (view only)" onMouseDown={(e) => { e.preventDefault(); setFmt(f => ({ ...f, bold: !f.bold })); }}><Bold size={14} /></button>
              <button type="button" className={`office-icon-btn${fmt.italic ? ' is-active' : ''}`} title="Italic (view only)" onMouseDown={(e) => { e.preventDefault(); setFmt(f => ({ ...f, italic: !f.italic })); }}><Italic size={14} /></button>
              <button type="button" className={`office-icon-btn${fmt.align === 'left' ? ' is-active' : ''}`} title="Align left" onMouseDown={(e) => { e.preventDefault(); setFmt(f => ({ ...f, align: 'left' })); }}><AlignLeft size={14} /></button>
              <button type="button" className={`office-icon-btn${fmt.align === 'center' ? ' is-active' : ''}`} title="Align center" onMouseDown={(e) => { e.preventDefault(); setFmt(f => ({ ...f, align: 'center' })); }}><AlignCenter size={14} /></button>
              <button type="button" className={`office-icon-btn${fmt.align === 'right' ? ' is-active' : ''}`} title="Align right" onMouseDown={(e) => { e.preventDefault(); setFmt(f => ({ ...f, align: 'right' })); }}><AlignRight size={14} /></button>
            </div>
            <div className="office-tool-group">
              <OfficeSelect width={172} title="Number format for the selected cell (view only)" icon={<Hash size={12} />}
                value={selNumFmt} options={NUM_FORMATS}
                onChange={(v) => setNumFmt(m => { const n = { ...m }; if (v === 'general') delete n[selKey]; else n[selKey] = v; return n; })} />
            </div>
            <div className="office-tool-group">
              <button type="button" className="office-icon-btn" title="Add row" onMouseDown={(e) => { e.preventDefault(); addRow(); }}><Plus size={14} /> row</button>
              <button type="button" className="office-icon-btn" title="Add column" onMouseDown={(e) => { e.preventDefault(); addCol(); }}><Plus size={14} /> col</button>
            </div>
          </>
        )}
      </OfficeChrome>
      <AgentEditBanner paneId={pane.id} path={pane.path} />
      {!isSource && (
        <div className="office-formulabar">
          <input
            className="office-namebox"
            value={nameInput ?? `${colLabel(sel.c)}${sel.r + 1}`}
            spellCheck={false}
            onChange={(e) => setNameInput(e.target.value)}
            onFocus={() => setNameInput(`${colLabel(sel.c)}${sel.r + 1}`)}
            onBlur={() => setNameInput(null)}
            onKeyDown={(e) => { if (e.key === 'Enter') { jumpToName((e.target as HTMLInputElement).value); setNameInput(null); (e.target as HTMLInputElement).blur(); } }}
          />
          <span className="office-fx">fx</span>
          <input
            className="office-formulainput"
            value={selRaw}
            readOnly={pane.isReadOnly}
            spellCheck={false}
            onFocus={() => setEditing(sel)}
            onChange={(e) => { setEditing(sel); setCell(sel.r, sel.c, e.target.value); }}
            onKeyDown={(e) => { if (e.key === 'Enter') { setEditing(null); (e.target as HTMLInputElement).blur(); navigate(1, 0, false); } }}
          />
        </div>
      )}
      {isSource ? (
        <OfficeSourceEditor pane={pane} language="csv" />
      ) : (
        <div className="office-sheet-scroll" ref={scrollRef} tabIndex={0} onKeyDown={onGridKeyDown}>
          <div className="office-sheet-viewport" style={{ zoom }}>
          <table className="office-sheet">
            <colgroup>
              <col style={{ width: ROWHEAD_W }} />
              {Array.from({ length: colCount }, (_, c) => (<col key={c} style={{ width: colW(c) }} />))}
            </colgroup>
            <thead>
              <tr>
                <th className="office-sheet-corner" />
                {Array.from({ length: colCount }, (_, c) => (
                  <th key={c} className={`office-sheet-colhead${sel.c === c ? ' is-active' : ''}${c >= range.c0 && c <= range.c1 && !rangeSingle ? ' is-in-range' : ''}`}>
                    <span className="office-sheet-headcell">
                      {!pane.isReadOnly && (
                        <button type="button" className="office-sheet-add" title="Insert column before" onClick={() => insertCol(c)}><Plus size={10} /></button>
                      )}
                      <span>{colLabel(c)}</span>
                      {!pane.isReadOnly && (
                        <button type="button" className="office-sheet-del" title="Delete column" onClick={() => delCol(c)}><Trash2 size={10} /></button>
                      )}
                    </span>
                    <span className="office-col-resizer" title="Drag to resize column" onPointerDown={startColResize(c)} />
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {Array.from({ length: rowCount }, (_, r) => (
                <tr key={r} style={{ height: rowPx(r) }}>
                  <th className={`office-sheet-rowhead${sel.r === r ? ' is-active' : ''}${r >= range.r0 && r <= range.r1 && !rangeSingle ? ' is-in-range' : ''}`}>
                    <span className="office-sheet-headcell">
                      {!pane.isReadOnly && (
                        <button type="button" className="office-sheet-add" title="Insert row above" onClick={() => insertRow(r)}><Plus size={10} /></button>
                      )}
                      <span>{r + 1}</span>
                      {rows[r] && !pane.isReadOnly && (
                        <button type="button" className="office-sheet-del" title="Delete row" onClick={() => delRow(r)}><Trash2 size={10} /></button>
                      )}
                    </span>
                  </th>
                  {Array.from({ length: colCount }, (_, c) => {
                    const mk = mergeAt.kind.get(`${r},${c}`);
                    if (mk === 'covered') return null; // painted by its merge anchor
                    const sp = mergeAt.span.get(`${r},${c}`);
                    const raw = rows[r]?.[c] ?? '';
                    const isFormula = raw.startsWith('=');
                    const isSel = sel.r === r && sel.c === c;
                    const inR = inRange(r, c);
                    const base = editing && editing.r === r && editing.c === c ? raw : (isFormula ? displayValue(rows, r, c) : raw);
                    const nf = numFmt[`${safeActive},${r},${c}`];
                    const shown = nf ? formatNumber(base, nf) : base;
                    // File-driven style (fills/fonts/alignment from styles.xml),
                    // layered under the view-only toolbar toggles for the active cell.
                    const cs = srender?.cellStyles?.[`${r},${c}`];
                    const tdStyle: React.CSSProperties = {};
                    if (cs?.fill) tdStyle.background = cs.fill;
                    if (cs?.valign) tdStyle.verticalAlign = cs.valign;
                    const cellStyle: React.CSSProperties = {};
                    if (cs?.color) cellStyle.color = cs.color;
                    if (cs?.bold) cellStyle.fontWeight = 700;
                    if (cs?.italic) cellStyle.fontStyle = 'italic';
                    if (cs?.underline) cellStyle.textDecoration = 'underline';
                    if (cs?.align) cellStyle.textAlign = cs.align;
                    if (cs?.wrap) { cellStyle.whiteSpace = 'normal'; cellStyle.overflow = 'visible'; cellStyle.textOverflow = 'clip'; }
                    if (isSel) {
                      cellStyle.fontWeight = fmt.bold ? 700 : (cellStyle.fontWeight || 400);
                      cellStyle.fontStyle = fmt.italic ? 'italic' : (cellStyle.fontStyle || 'normal');
                      cellStyle.textAlign = fmt.align;
                    }
                    return (
                      <td key={c} colSpan={sp?.cs} rowSpan={sp?.rs} style={tdStyle} className={`office-sheet-cell${isFormula ? ' is-formula' : ''}${isSel ? ' is-selected' : ''}${inR && !isSel ? ' is-in-range' : ''}${sp ? ' is-merged' : ''}`}
                        onMouseDown={(e) => select(r, c, e.shiftKey)}>
                        {editing && editing.r === r && editing.c === c ? (
                          <input
                            autoFocus
                            className="office-sheet-input"
                            defaultValue={raw}
                            onFocus={() => setEditing({ r, c })}
                            onChange={(e) => setCell(r, c, e.target.value)}
                            onBlur={() => setEditing(null)}
                            onKeyDown={(e) => {
                              if (e.key === 'Enter') { e.preventDefault(); (e.target as HTMLInputElement).blur(); navigate(1, 0, false); }
                              else if (e.key === 'Escape') { e.preventDefault(); setEditing(null); }
                            }}
                          />
                        ) : (
                          <div className="office-sheet-display" style={cellStyle} title={isFormula ? raw : undefined}
                            onDoubleClick={() => !pane.isReadOnly && setEditing({ r, c })}>{shown}</div>
                        )}
                      </td>
                    );
                  })}
                </tr>
              ))}
            </tbody>
          </table>
          {imageOverlays.length > 0 && (
            <div className="office-sheet-images" aria-hidden>
              {imageOverlays.map((im, i) => (
                <img
                  key={i}
                  className="office-sheet-image"
                  src={im.url}
                  alt=""
                  draggable={false}
                  style={{ left: im.left, top: im.top, width: im.width, height: im.height }}
                />
              ))}
            </div>
          )}
          </div>
        </div>
      )}
      {!isSource && (
        <div className="office-sheet-tabs">
          {sheets.map((s, i) => (
            <div
              key={i}
              className={`office-sheet-tab${i === safeActive ? ' is-active' : ''}`}
              title="Click to switch · double-click to rename"
              onClick={() => setActive(i)}
              onDoubleClick={() => !pane.isReadOnly && startRename(i, s.name)}
            >
              {renaming === i ? (
                <input
                  className="office-sheet-tab-input"
                  autoFocus
                  value={renameVal}
                  spellCheck={false}
                  onChange={(e) => setRenameVal(e.target.value)}
                  onBlur={() => commitRename(i)}
                  onClick={(e) => e.stopPropagation()}
                  onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); commitRename(i); } else if (e.key === 'Escape') { e.preventDefault(); setRenaming(null); } }}
                />
              ) : (
                <span className="office-sheet-tab-name">{s.name}</span>
              )}
              {!pane.isReadOnly && sheets.length > 1 && renaming !== i && (
                <button type="button" className="office-sheet-tab-x" title="Delete sheet" onClick={(e) => { e.stopPropagation(); deleteSheet(i); }}><X size={10} /></button>
              )}
            </div>
          ))}
          {!pane.isReadOnly && (
            <button type="button" className="office-sheet-tab-add" title="Add sheet" onClick={addSheet}><Plus size={12} /></button>
          )}
        </div>
      )}
      {!isSource && (
        <div className="office-statusbar">
          <span className="office-status-tag">{sheets[safeActive]?.name || 'Sheet1'}</span>
          <span className="office-status-sep">·</span>
          <span className="office-status-tag">
            {rangeSingle ? `${colLabel(sel.c)}${sel.r + 1}` : `${colLabel(range.c0)}${range.r0 + 1}:${colLabel(range.c1)}${range.r1 + 1}`}
          </span>
          <span className="office-statusbar-spacer" />
          <div className="office-zoom" role="group" aria-label="Grid zoom">
            <button type="button" className="office-zoom-btn" title="Zoom out" onClick={() => setZoom(z => Math.max(0.5, Math.round((z - 0.1) * 100) / 100))}>−</button>
            <button type="button" className="office-zoom-pct" title="Reset zoom to 100%" onClick={() => setZoom(1)}>{Math.round(zoom * 100)}%</button>
            <button type="button" className="office-zoom-btn" title="Zoom in" onClick={() => setZoom(z => Math.min(2, Math.round((z + 0.1) * 100) / 100))}>+</button>
          </div>
          {stats.count > 0 && (
            <>
              <span>Average: {round4(stats.avg)}</span>
              <span className="office-status-sep">·</span>
              <span>Sum: {round4(stats.sum)}</span>
              <span className="office-status-sep">·</span>
              <span>Min: {round4(stats.min)}</span>
              <span className="office-status-sep">·</span>
              <span>Max: {round4(stats.max)}</span>
              <span className="office-status-sep">·</span>
              <span>Count: {stats.count}</span>
            </>
          )}
        </div>
      )}
    </div>
  );
};
