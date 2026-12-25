/**
 * officeInterop.ts — real-world office file interop for the agent-app canvases.
 *
 * Design (per the "text master + export" model):
 *  - Every office canvas keeps a plain-text master in `pane.content`
 *    (HTML for documents, CSV for spreadsheets). That master is what the agent
 *    edits/diffs in Source view.
 *  - Opening an external binary (.docx/.xlsx) imports it DOWN to a master
 *    here; saving/exporting encodes the master back UP to a universally viewable
 *    format (real OOXML/ODF via SheetJS, Word-HTML .doc via
 *    html-docx-js) and writes it in place through the host's write_file_b64.
 *  - PDF is a viewer (rendered by PdfCanvas via pdf.js); it is never round-tripped
 *    to a text master, so it has no import/export encoding here.
 *
 * The bytes are fetched from the loopback media route (getMediaUrl) which streams
 * any absolute path, so no extra host read action is needed for opening.
 */
import * as XLSX from 'xlsx';
import mammoth from 'mammoth/mammoth.browser';
import JSZip from 'jszip';
import { getMediaUrl } from '../../utils/media';

// ── byte/base64 helpers ──────────────────────────────────────────────────────
export function arrayBufferToBase64(buf: ArrayBuffer): string {
  const bytes = new Uint8Array(buf);
  let binary = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode.apply(null, Array.from(bytes.subarray(i, i + chunk)) as any);
  }
  return btoa(binary);
}

export function base64ToArrayBuffer(b64: string): ArrayBuffer {
  const binary = atob(b64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes.buffer;
}

/** Fetch a file's raw bytes through the loopback media route. */
export async function fetchBinary(path: string): Promise<ArrayBuffer> {
  const res = await fetch(getMediaUrl(path));
  if (!res.ok) throw new Error(`Failed to read file bytes (${res.status})`);
  return res.arrayBuffer();
}

// Extensions that must be IMPORTED as binary OOXML (mammoth / SheetJS / JSZip).
// Note: documents are ALWAYS persisted as universal Word-HTML `.doc` (text), so
// a binary doc extension is import-only — we never encode `.docx` back out.
const BINARY_DOC = ['docx', 'dotx', 'docm'];
const BINARY_SHEET = ['xlsx', 'xls', 'xlsm', 'ods'];

export function isBinaryOfficePath(path: string | undefined, kind: 'document' | 'spreadsheet'): boolean {
  if (!path) return false;
  const lower = path.toLowerCase();
  const ext = lower.split('.').pop() || '';
  if (kind === 'document') return BINARY_DOC.includes(ext);
  return BINARY_SHEET.includes(ext);
}

// ── IMPORT: binary file -> text master ────────────────────────────────────────

/** .docx -> HTML body master via mammoth (headings, lists, bold/italic, links). */
export async function importDocument(path: string): Promise<string> {
  const buf = await fetchBinary(path);
  const { value } = await mammoth.convertToHtml({ arrayBuffer: buf });
  return value.trim();
}

/**
 * A .docx carries its look in word/styles.xml (docDefaults run properties) and
 * word/theme/theme1.xml (the major/minor typefaces). mammoth reduces the body to
 * semantic HTML but throws all of that away, so a real report opens in a generic
 * sans rather than its Calibri/heading face. We read just the representative
 * fonts + default text colour and hand them to the canvas as a DISPLAY-ONLY hint;
 * the editable HTML master stays plain (what the agent diffs).
 */
export interface DocDeckTheme {
  fontFace?: string;   // body latin typeface (docDefaults ascii, else theme minor)
  headingFont?: string;// theme major latin typeface (headings)
  textColor?: string;  // #rrggbb docDefaults colour, when explicitly set
}

async function documentThemeFromZip(zip: JSZip): Promise<DocDeckTheme | undefined> {
  let fontFace: string | undefined;
  let headingFont: string | undefined;
  let textColor: string | undefined;
  const clean = (f?: string) => (f ? f.replace(/^"|"$/g, '').trim() || undefined : undefined);

  const themePath =
    (zip.files['word/theme/theme1.xml'] && 'word/theme/theme1.xml') ||
    Object.keys(zip.files).find((n) => /^word\/theme\/theme\d+\.xml$/.test(n));
  if (themePath) {
    const xml = await zip.files[themePath].async('string');
    headingFont = clean((/<a:majorFont>[\s\S]*?<a:latin[^>]*typeface="([^"]+)"/.exec(xml) || [])[1]);
    fontFace = clean((/<a:minorFont>[\s\S]*?<a:latin[^>]*typeface="([^"]+)"/.exec(xml) || [])[1]);
  }

  if (zip.files['word/styles.xml']) {
    const sxml = await zip.files['word/styles.xml'].async('string');
    const dd = (/<w:docDefaults>([\s\S]*?)<\/w:docDefaults>/.exec(sxml) || [])[1] || '';
    const ascii = (/<w:rFonts[^>]*w:ascii="([^"]+)"/.exec(dd) || [])[1];
    if (ascii) fontFace = clean(ascii);
    const col = (/<w:color[^>]*w:rgb="([0-9A-Fa-f]{6})"/.exec(dd) || [])[1];
    if (col) textColor = '#' + col;
  }

  if (!fontFace && !headingFont && !textColor) return undefined;
  return { fontFace, headingFont, textColor };
}

/** Import a .docx once, returning the HTML master and its display theme. */
export async function importDocumentRich(path: string): Promise<{ html: string; theme?: DocDeckTheme }> {
  const buf = await fetchBinary(path);
  const { value } = await mammoth.convertToHtml({ arrayBuffer: buf });
  const theme = await JSZip.loadAsync(buf).then(documentThemeFromZip).catch(() => undefined);
  return { html: value.trim(), theme };
}


/** .xlsx/.xls/.ods -> CSV master (all sheets) via SheetJS. */
export async function importSpreadsheet(path: string): Promise<string> {
  const buf = await fetchBinary(path);
  const wb = XLSX.read(new Uint8Array(buf), { type: 'array' });
  const sheets: SheetBlock[] = wb.SheetNames.map((n) => ({
    name: n,
    csv: XLSX.utils.sheet_to_csv(wb.Sheets[n] || {}),
  }));
  return serializeSheets(sheets.length ? sheets : [{ name: 'Sheet1', csv: '' }]);
}

// ── spreadsheet display-only render hints ────────────────────────────────────
//
// The CSV master carries VALUES only; SheetJS also exposes the geometry a real
// workbook needs (merged cells, custom column widths / row heights) and — via the
// raw package zip — the floating images Excel anchors to cells but never puts in
// the grid. We capture all of that ONCE at import into a side-channel that lives
// on the pane (pane.officeSheetRender) and is used ONLY to draw the canvas. The
// agent still diffs the plain CSV master; nothing here round-trips to disk, so
// the "text master + export" model is untouched.

/** A merged rectangle anchored at (r,c) spanning rs rows × cs cols. */
export interface SheetMerge { r: number; c: number; rs: number; cs: number }
/** An anchored image: cell span + EMU sub-cell offsets (px = emu / 9525). */
export interface SheetImage {
  url: string;
  fromR: number; fromC: number; toR: number; toC: number;
  fromRoff: number; fromCoff: number; toRoff: number; toCoff: number;
}
/** Per-cell visual style resolved from xl/styles.xml (display-only). */
export interface CellStyle {
  fill?: string;      // #rrggbb background
  color?: string;     // #rrggbb font colour
  bold?: boolean;
  italic?: boolean;
  underline?: boolean;
  align?: 'left' | 'center' | 'right';
  valign?: 'top' | 'center' | 'bottom';
  wrap?: boolean;
}
export interface SheetRender {
  colW?: number[];   // pixel width per column index
  rowH?: number[];   // pixel height per row index
  merges?: SheetMerge[];
  images?: SheetImage[];
  cellStyles?: Record<string, CellStyle>; // key "r,c" (0-based)
}
export type SheetRenderMap = Record<string, SheetRender>;

/** Import a spreadsheet's grid geometry + embedded images for rendering. */
export async function importSpreadsheetMeta(path: string): Promise<SheetRenderMap> {
  const buf = await fetchBinary(path);
  const wb = XLSX.read(new Uint8Array(buf), { type: 'array' });
  const render: SheetRenderMap = {};
  wb.SheetNames.forEach((name) => {
    const ws = (wb.Sheets[name] || {}) as any;
    const r: SheetRender = {};
    const cols = ws['!cols'];
    if (Array.isArray(cols) && cols.some(Boolean)) {
      r.colW = cols.map((c: any) => (c ? Math.round(c.wpx ?? ((c.width ?? 8.43) * 7 + 5)) : 0));
    }
    const rows = ws['!rows'];
    if (Array.isArray(rows) && rows.some(Boolean)) {
      r.rowH = rows.map((rw: any) => (rw ? Math.round(rw.hpx ?? ((rw.hpt ?? 15) * 96 / 72)) : 0));
    }
    const merges = ws['!merges'];
    if (Array.isArray(merges) && merges.length) {
      r.merges = merges
        .map((m: any) => ({ r: m.s.r, c: m.s.c, rs: m.e.r - m.s.r + 1, cs: m.e.c - m.s.c + 1 }))
        .filter((m) => m.rs > 1 || m.cs > 1);
    }
    render[name] = r;
  });
  // Embedded drawings (images) live in the package zip, which SheetJS ignores.
  try {
    const zip = await JSZip.loadAsync(buf);
    await attachSheetImages(render, wb.SheetNames, zip);
    await attachSheetStyles(render, wb.SheetNames, zip);
  } catch { /* image/style extraction is best-effort */ }
  return render;
}

function mediaMime(p: string): string {
  const ext = (p.split('.').pop() || '').toLowerCase();
  const map: Record<string, string> = {
    png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif',
    bmp: 'image/bmp', webp: 'image/webp', svg: 'image/svg+xml', tiff: 'image/tiff',
  };
  return map[ext] || 'image/png';
}

/** Resolve a relationship Target (../media/x.png) against a package base dir. */
function resolveRel(baseDir: string, target: string): string {
  const parts = (baseDir + '/' + target).split('/');
  const out: string[] = [];
  for (const seg of parts) {
    if (seg === '.' || seg === '') continue;
    if (seg === '..') out.pop();
    else out.push(seg);
  }
  return out.join('/');
}

/** Pull `<a:off>`-free cell anchor numbers out of a drawing <xdr:from>/<xdr:to>. */
function anchorNum(block: string, tag: string): number {
  const m = new RegExp(`<xdr:${tag}>([^<]*)</xdr:${tag}>`).exec(block);
  return m ? (parseInt(m[1], 10) || 0) : 0;
}

async function attachSheetImages(render: SheetRenderMap, sheetNames: string[], zip: JSZip): Promise<void> {
  for (let i = 0; i < sheetNames.length; i++) {
    const sheetRelPath = `xl/worksheets/_rels/sheet${i + 1}.xml.rels`;
    if (!zip.files[sheetRelPath]) continue;
    const sheetRels = await zip.files[sheetRelPath].async('string');
    const dm = /<Relationship[^>]*Type="[^"]*\/drawing"[^>]*Target="([^"]+)"/.exec(sheetRels);
    if (!dm) continue;
    const drawingPath = resolveRel('xl/worksheets', dm[1]);
    const dFile = zip.files[drawingPath];
    if (!dFile) continue;
    const drawXml = await dFile.async('string');
    // rId -> media package path for THIS drawing.
    const ridToMedia: Record<string, string> = {};
    const dRelPath = drawingPath.replace(/\/drawings\//, '/drawings/_rels/') + '.rels';
    if (zip.files[dRelPath]) {
      const drx = await zip.files[dRelPath].async('string');
      for (const m of drx.matchAll(/<Relationship[^>]*Id="([^"]+)"[^>]*Target="([^"]+)"/g)) {
        ridToMedia[m[1]] = resolveRel('xl/drawings', m[2]);
      }
    }
    const images: SheetImage[] = [];
    const anchors = drawXml.split(/<xdr:twoCellAnchor|<xdr:oneCellAnchor/).slice(1);
    for (const a of anchors) {
      const embed = /r:embed="([^"]+)"/.exec(a)?.[1];
      if (!embed) continue;
      const media = ridToMedia[embed];
      if (!media || !zip.files[media]) continue;
      const from = /<xdr:from>([\s\S]*?)<\/xdr:from>/.exec(a)?.[1] || '';
      const to = /<xdr:to>([\s\S]*?)<\/xdr:to>/.exec(a)?.[1] || '';
      if (!from) continue;
      const b64 = await zip.files[media].async('base64');
      images.push({
        url: `data:${mediaMime(media)};base64,${b64}`,
        fromC: anchorNum(from, 'col'), fromR: anchorNum(from, 'row'),
        fromCoff: anchorNum(from, 'colOff'), fromRoff: anchorNum(from, 'rowOff'),
        toC: to ? anchorNum(to, 'col') : anchorNum(from, 'col') + 1,
        toR: to ? anchorNum(to, 'row') : anchorNum(from, 'row') + 1,
        toCoff: to ? anchorNum(to, 'colOff') : 0, toRoff: to ? anchorNum(to, 'rowOff') : 0,
      });
    }
    if (images.length) {
      if (!render[sheetNames[i]]) render[sheetNames[i]] = {};
      render[sheetNames[i]].images = images;
    }
  }
}

// ── cell styles (fills / fonts / alignment) ─────────────────────────────────
//
// SheetJS community reads VALUES but not the styling a real workbook applies, so
// the coloured header bands, bold labels and centred titles in the source .xlsx
// vanish into a plain grid. We resolve xl/styles.xml (fonts + fills + cellXfs)
// against xl/theme/theme1.xml, then walk each worksheet's `s="N"` cell attribute
// to rebuild the look as a display-only map. Like merges/images this never
// round-trips to disk — the CSV master stays plain text for the agent to diff.

interface RawFont { bold?: boolean; italic?: boolean; underline?: boolean; color?: string }
interface RawFill { type?: string; fg?: string }
interface RawXf { fontId: number; fillId: number; align?: string; valign?: string; wrap?: boolean }

/** #rrggbb lightened/darkened toward white(black) by an OOXML tint (-1..1). */
function applyTint(hex: string, tint: number): string {
  if (!tint) return hex;
  const n = parseInt(hex.slice(1), 16);
  let r = (n >> 16) & 255, g = (n >> 8) & 255, b = n & 255;
  if (tint < 0) { const f = 1 + tint; r = Math.round(r * f); g = Math.round(g * f); b = Math.round(b * f); }
  else { const f = 1 - tint; r = Math.round(r * f + 255 * tint); g = Math.round(g * f + 255 * tint); b = Math.round(b * f + 255 * tint); }
  return '#' + ((1 << 24) + (r << 16) + (g << 8) + b).toString(16).slice(1);
}

/** Resolve a `<color/>`/`<fgColor/>` element string to #rrggbb via rgb|theme|indexed. */
function resolveColor(seg: string, theme: string[]): string | undefined {
  const tint = parseFloat((/tint="(-?[\d.]+)"/.exec(seg) || [])[1] || '0');
  let base: string | undefined;
  const rgb = (/rgb="([0-9A-Fa-f]{6,8})"/.exec(seg) || [])[1];
  if (rgb) base = '#' + rgb.slice(-6);
  else {
    const th = (/theme="(\d+)"/.exec(seg) || [])[1];
    if (th != null) base = theme[+th] || undefined;
  }
  if (!base) return undefined;
  return tint ? applyTint(base, tint) : base;
}

/**
 * Parse an OOXML `<a:clrScheme>` into both the xlsx `theme="N"` index array and a
 * schemeClr-NAME map (bg1/tx1/bg2/tx2/accent1..6/hlink/folHlink). The clrScheme
 * block is identical across OOXML packages; we use it to theme spreadsheets.
 */
function parseClrScheme(xml: string): { arr: string[]; byName: Record<string, string> } {
  const scheme = (/<a:clrScheme[^>]*>([\s\S]*?)<\/a:clrScheme>/.exec(xml) || [])[1] || '';
  const grab = (name: string): string => {
    const blk = (new RegExp(`<a:${name}>([\\s\\S]*?)</a:${name}>`).exec(scheme) || [])[1] || '';
    // srgbClr uses val=""; sysClr carries the resolved fallback in lastClr="".
    const hex = (/(?:val|lastClr)="([0-9A-Fa-f]{6})"/.exec(blk) || [])[1];
    return hex ? '#' + hex : '';
  };
  // clrScheme declaration order: dk1, lt1, dk2, lt2, accent1..6, hlink, folHlink
  const dk1 = grab('dk1') || '#000000', lt1 = grab('lt1') || '#FFFFFF', dk2 = grab('dk2') || '#000000', lt2 = grab('lt2') || '#FFFFFF';
  const accents = [1, 2, 3, 4, 5, 6].map((i) => grab('accent' + i));
  const byName: Record<string, string> = {
    dk1, tx1: dk1, lt1, bg1: lt1, dk2, tx2: dk2, lt2, bg2: lt2,
    hlink: grab('hlink') || '#0563C1', folHlink: grab('folHlink') || '#954F72',
  };
  accents.forEach((c, i) => { if (c) byName['accent' + (i + 1)] = c; });
  // xlsx theme index order swaps the first two pairs (lt1/dk1, lt2/dk2)
  return { arr: [lt1, dk1, lt2, dk2, ...accents, byName.hlink, byName.folHlink], byName };
}

/** Theme colour array in xlsx `theme="N"` index order (0=lt1,1=dk1,2=lt2,3=dk2,4..=accents). */
async function parseThemeColors(zip: JSZip): Promise<string[]> {
  const f = zip.files['xl/theme/theme1.xml'];
  if (!f) return [];
  return parseClrScheme(await f.async('string')).arr;
}


async function parseXlsxStyles(zip: JSZip): Promise<{ fonts: RawFont[]; fills: RawFill[]; xfs: RawXf[] }> {
  const f = zip.files['xl/styles.xml'];
  if (!f) return { fonts: [], fills: [], xfs: [] };
  const xml = await f.async('string');
  const theme = await parseThemeColors(zip);

  const fontsBlock = (/<fonts[^>]*>([\s\S]*?)<\/fonts>/.exec(xml) || [])[1] || '';
  const fonts: RawFont[] = Array.from(fontsBlock.matchAll(/<font>([\s\S]*?)<\/font>/g)).map((m) => {
    const seg = m[1];
    const colorSeg = (/<color[^>]*\/>/.exec(seg) || [])[0];
    return {
      bold: /<b\b(?![a-zA-Z])/.test(seg),
      italic: /<i\b(?![a-zA-Z])/.test(seg),
      underline: /<u\b(?![a-zA-Z])/.test(seg),
      color: colorSeg ? resolveColor(colorSeg, theme) : undefined,
    };
  });

  const fillsBlock = (/<fills[^>]*>([\s\S]*?)<\/fills>/.exec(xml) || [])[1] || '';
  const fills: RawFill[] = Array.from(fillsBlock.matchAll(/<fill>([\s\S]*?)<\/fill>/g)).map((m) => {
    const seg = m[1];
    const type = (/<patternFill[^>]*patternType="([^"]*)"/.exec(seg) || [])[1];
    const fg = (/<fgColor[^>]*\/>/.exec(seg) || [])[0];
    return { type, fg: fg ? resolveColor(fg, theme) : undefined };
  });

  const xfsBlock = (/<cellXfs[^>]*>([\s\S]*?)<\/cellXfs>/.exec(xml) || [])[1] || '';
  const xfs: RawXf[] = Array.from(xfsBlock.matchAll(/<xf\b([\s\S]*?)(?:\/>|<\/xf>)/g)).map((m) => {
    const seg = m[1];
    return {
      fontId: parseInt((/fontId="(\d+)"/.exec(seg) || [])[1] || '0', 10),
      fillId: parseInt((/fillId="(\d+)"/.exec(seg) || [])[1] || '0', 10),
      align: (/horizontal="([^"]+)"/.exec(seg) || [])[1],
      valign: (/vertical="([^"]+)"/.exec(seg) || [])[1],
      wrap: /wrapText="(?:1|true)"/.test(seg),
    };
  });
  return { fonts, fills, xfs };
}

function buildCellStyle(xf: RawXf, fonts: RawFont[], fills: RawFill[]): CellStyle | undefined {
  const font = fonts[xf.fontId];
  const fill = fills[xf.fillId];
  const cs: CellStyle = {};
  if (font) {
    if (font.bold) cs.bold = true;
    if (font.italic) cs.italic = true;
    if (font.underline) cs.underline = true;
    if (font.color) cs.color = font.color;
  }
  if (fill && fill.type && fill.type !== 'none' && fill.type !== 'gray125' && fill.fg) cs.fill = fill.fg;
  if (xf.align === 'left' || xf.align === 'center' || xf.align === 'right') cs.align = xf.align;
  if (xf.valign === 'top' || xf.valign === 'center' || xf.valign === 'bottom') cs.valign = xf.valign;
  if (xf.wrap) cs.wrap = true;
  return Object.keys(cs).length ? cs : undefined;
}

/** Ordered worksheet xml package paths matching sheetNames (via workbook.xml + rels). */
async function mapSheetFiles(zip: JSZip, sheetNames: string[]): Promise<(string | undefined)[]> {
  let wbXml = '', relsXml = '';
  if (zip.files['xl/workbook.xml']) wbXml = await zip.files['xl/workbook.xml'].async('string');
  if (zip.files['xl/_rels/workbook.xml.rels']) relsXml = await zip.files['xl/_rels/workbook.xml.rels'].async('string');
  const ridToTarget: Record<string, string> = {};
  for (const m of relsXml.matchAll(/<Relationship[^>]*Id="([^"]+)"[^>]*Target="([^"]+)"/g)) ridToTarget[m[1]] = m[2];
  const sheetTags = wbXml.match(/<sheet\b[^>]*\/>/g) || [];
  return sheetNames.map((_, i) => {
    const rid = (/r:id="([^"]+)"/.exec(sheetTags[i] || '') || [])[1];
    const target = rid ? ridToTarget[rid] : undefined;
    return target ? resolveRel('xl/', target) : `xl/worksheets/sheet${i + 1}.xml`;
  });
}

async function attachSheetStyles(render: SheetRenderMap, sheetNames: string[], zip: JSZip): Promise<void> {
  const { fonts, fills, xfs } = await parseXlsxStyles(zip);
  if (!xfs.length) return;
  const paths = await mapSheetFiles(zip, sheetNames);
  for (let i = 0; i < sheetNames.length; i++) {
    const path = paths[i];
    if (!path || !zip.files[path]) continue;
    const xml = await zip.files[path].async('string');
    const cellStyles: Record<string, CellStyle> = {};
    for (const m of xml.matchAll(/<c\b([^>]*?)(?:\/>|>([\s\S]*?)<\/c>)/g)) {
      const attrs = m[1] || '';
      const rAttr = (/r="([A-Za-z]+\d+)"/.exec(attrs) || [])[1];
      const sAttr = (/s="(\d+)"/.exec(attrs) || [])[1];
      if (!rAttr || !sAttr) continue;
      const si = +sAttr;
      if (si === 0) continue;
      const xf = xfs[si];
      if (!xf) continue;
      const cs = buildCellStyle(xf, fonts, fills);
      if (!cs) continue;
      try {
        const { r, c } = XLSX.utils.decode_cell(rAttr);
        cellStyles[`${r},${c}`] = cs;
      } catch { /* skip malformed ref */ }
    }
    if (Object.keys(cellStyles).length) {
      if (!render[sheetNames[i]]) render[sheetNames[i]] = {};
      render[sheetNames[i]].cellStyles = cellStyles;
    }
  }
}

// ── EXPORT: text master -> universal bytes ────────────────────────────────────

/**
 * A spreadsheet master may hold several sheets ("pages") in one file. A single
 * sheet is stored as plain CSV (backwards compatible); two or more are separated
 * by a lone `=== SHEET: Name ===` marker line, which is still readable/editable
 * text for the agent and round-trips to a real multi-worksheet .xlsx/.ods.
 */
export interface SheetBlock { name: string; csv: string }
const SHEET_SEP = /^=== SHEET: (.*) ===\s*$/;

export function parseSheets(master: string): SheetBlock[] {
  const lines = (master || '').replace(/\r\n/g, '\n').split('\n');
  const sheets: SheetBlock[] = [];
  let cur: { name: string; lines: string[] } | null = null;
  const flush = () => { if (cur) sheets.push({ name: cur.name, csv: cur.lines.join('\n') }); };
  for (const line of lines) {
    const m = line.match(SHEET_SEP);
    if (m) { flush(); cur = { name: (m[1] || '').trim() || `Sheet${sheets.length + 1}`, lines: [] }; }
    else if (cur) cur.lines.push(line);
    else { cur = { name: 'Sheet1', lines: [line] }; }  // content before any marker
  }
  flush();
  return sheets.length ? sheets : [{ name: 'Sheet1', csv: '' }];
}

export function serializeSheets(sheets: SheetBlock[]): string {
  const clean = sheets.length ? sheets : [{ name: 'Sheet1', csv: '' }];
  if (clean.length === 1) return clean[0].csv || '';
  return clean.map((s) => `=== SHEET: ${s.name} ===\n${(s.csv || '').replace(/\n+$/, '')}`).join('\n\n') + '\n';
}

// Excel/ODF worksheet names: <=31 chars, none of []:*?/\ and not blank.
function safeSheetName(name: string, index: number): string {
  const cleaned = (name || '').replace(/[\[\]:*?/\\]/g, ' ').trim().slice(0, 31);
  return cleaned || `Sheet${index + 1}`;
}

/** CSV (possibly multi-sheet) master -> .xlsx/.ods workbook bytes. */
export function exportSpreadsheet(csv: string, path: string): Uint8Array {
  const ext = (path.toLowerCase().split('.').pop() || '').trim();
  const bookType: XLSX.BookType = ext === 'ods' ? 'ods' : 'xlsx';
  const blocks = parseSheets(csv);
  const wb = XLSX.utils.book_new();
  blocks.forEach((b, i) => {
    const tmp = XLSX.read(b.csv || '', { type: 'string' });
    const src = tmp.Sheets[tmp.SheetNames[0]] || {};
    XLSX.utils.book_append_sheet(wb, src, safeSheetName(b.name, i));
  });
  const out = XLSX.write(wb, { bookType, type: 'array' });
  return new Uint8Array(out);
}

/**
 * HTML master -> Word document bytes. A document is persisted as a universal
 * Word-HTML `.doc` (opens in Word / WPS / LibreOffice / Google Docs); pure
 * `.html` targets keep the plain document shell. Documents are never encoded as
 * binary OOXML, so this is only reached for the odd `.docx`-style target.
 */
export async function exportDocument(html: string, path: string): Promise<Uint8Array> {
  const ext = (path.toLowerCase().split('.').pop() || '').trim();
  if (ext === 'html' || ext === 'htm') {
    return new TextEncoder().encode(wrapDocumentHtml(html));
  }
  return new TextEncoder().encode(wordHtmlDocument(html));
}

/** Word-HTML (.doc) shell that desktop word processors recognize and open. */
function wordHtmlDocument(bodyHtml: string): string {
  const inner = bodyHtml.replace(/^[\s\S]*?<body[^>]*>/i, '').replace(/<\/body>[\s\S]*$/i, '');
  return (
    '<html xmlns:o="urn:schemas-microsoft-com:office:office" ' +
    'xmlns:w="urn:schemas-microsoft-com:office:word" ' +
    'xmlns="http://www.w3.org/TR/REC-html40">' +
    '<head><meta charset="utf-8"><!--[if gte mso 9]><xml><w:WordDocument>' +
    '<w:View>Print</w:View><w:Zoom>100</w:Zoom></w:WordDocument></xml><![endif]-->' +
    '<style>@page{size:8.5in 11in;margin:1in}body{font-family:Calibri,sans-serif;font-size:11pt;color:#1a1a1a}</style>' +
    `</head><body>${inner}</body></html>`
  );
}

/** Ensure a full HTML document shell so Word/html-docx-js parses headings correctly. */
function wrapDocumentHtml(html: string): string {
  if (/<html[\s>]/i.test(html)) return html;
  return `<!DOCTYPE html><html><head><meta charset="utf-8"><title>Document</title></head><body>${html}</body></html>`;
}

/**
 * Encode a pane's text master to the BINARY bytes for its on-disk path. Returns
 * null when the path is text-native (the caller writes `encodeOfficeText(...)`).
 * Documents are always text (universal Word-HTML `.doc`), so they return null.
 */
export async function encodeOfficeBytes(
  kind: 'document' | 'spreadsheet',
  master: string,
  path: string,
): Promise<Uint8Array | null> {
  if (kind === 'document') return null;
  if (!isBinaryOfficePath(path, kind)) return null;
  return exportSpreadsheet(master, path);
}

/**
 * The text written to disk for a text-native office path: the document master is
 * wrapped in the universal Word-HTML `.doc` shell; spreadsheet CSV is stored as-is.
 */
export function encodeOfficeText(
  kind: 'document' | 'spreadsheet',
  master: string,
): string {
  if (kind === 'document') return wordHtmlDocument(master);
  return master;
}

/**
 * Turn raw on-disk text back into the editable master. A Word-HTML `.doc` is
 * reduced to its `<body>` inner HTML; other text masters pass through.
 */
export function decodeOfficeText(
  kind: 'document' | 'spreadsheet',
  raw: string,
): string {
  if (kind !== 'document') return raw;
  const m = raw.match(/<body[^>]*>([\s\S]*?)<\/body>/i);
  const inner = (m ? m[1] : raw).trim();
  return inner;
}

/** Import an external binary office file down to its text master. */
export async function importOfficeBytes(
  kind: 'document' | 'spreadsheet',
  path: string,
): Promise<string> {
  if (kind === 'document') return importDocument(path);
  return importSpreadsheet(path);
}

// ── shared helpers for the canvas chrome ─────────────────────────────────────

export type OfficeKind = 'document' | 'spreadsheet';

/** The universal save extension each canvas writes (document .doc, etc.). */
export const NATIVE_EXT: Record<OfficeKind, string> = { document: 'doc', spreadsheet: 'xlsx' };

/** Suggest a save filename by swapping the base name to the native extension. */
export function nativeSavePath(nameOrPath: string | undefined, kind: OfficeKind): string {
  const base = (nameOrPath || 'document').split('/').pop() || 'document';
  const stem = base.replace(/\.(doc\.html|docx?|dotx|docm|odt|html?|csv|tsv|xlsx?|xlsm|ods)$/i, '');
  return `${stem || 'document'}.${NATIVE_EXT[kind]}`;
}

/**
 * Build a self-contained, print-ready HTML document from a pane's text master.
 * Content is rendered on neutral paper (universally readable), independent of
 * the app's Material-You chrome, so what prints matches what Word/Calc/Impress
 * would produce for the same content.
 */
export function officePrintHtml(kind: OfficeKind, master: string, title: string): string {
  const shell = (body: string) =>
    `<!DOCTYPE html><html><head><meta charset="utf-8"><title>${escapeHtml(title)}</title>` +
    `<style>body{font-family:Georgia,'Times New Roman',serif;color:#111;background:#fff;margin:32px;line-height:1.5}` +
    `table{border-collapse:collapse}td,th{border:1px solid #bbb;padding:4px 8px;font:12px system-ui}` +
    `.slide{page-break-after:always;padding:24px 0}.slide:last-child{page-break-after:auto}</style>` +
    `</head><body>${body}</body></html>`;

  if (kind === 'document') return shell(wrapDocumentHtml(master).replace(/^<!DOCTYPE html>[\s\S]*?<body>/i, '').replace(/<\/body>[\s\S]*$/i, ''));

  const blocks = parseSheets(master || '');
  const tables = blocks.map((b) => {
    const wb = XLSX.read(b.csv || '', { type: 'string' });
    const sheet = wb.Sheets[wb.SheetNames[0]];
    const table = sheet ? XLSX.utils.sheet_to_html(sheet, { header: '', footer: '' }) : '';
    return blocks.length > 1 ? `<h3>${escapeHtml(b.name)}</h3>${table}` : table;
  }).join('');
  return shell(tables);
}

function escapeHtml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}
