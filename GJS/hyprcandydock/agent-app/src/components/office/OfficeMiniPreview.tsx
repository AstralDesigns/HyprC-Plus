import React, { useEffect, useRef, useState } from 'react';
import { Loader2, AlertTriangle, FileText, Table2 } from 'lucide-react';
import DOMPurify from 'dompurify';
import * as XLSX from 'xlsx';
import {
  fetchBinary,
  importDocumentRich,
  importSpreadsheet,
  parseSheets,
} from './officeInterop';
import { pdfjsLib, ensurePdfWorker } from './pdfWorker';

// ═══════════════════════════════════════════════════════════════════════════
//  OfficeMiniPreview.tsx — a tiny, read-only renderer for binary office + PDF
//  files, used by the Sidebar and workspace file-picker preview panes. It is a
//  glanceable thumbnail, NOT the editing canvas: the full DocumentCanvas /
//  SpreadsheetCanvas / PdfCanvas stay in the editor surface.
//
//  Reuses the exact import pipeline the canvases use at open time so what shows
//  here matches what the editor would import:
//    pdf      → pdf.js, first page rasterised to a PNG thumbnail
//    docx     → mammoth HTML, shown as a styled excerpt
//    xlsx/ods → SheetJS, first sheet as a compact table
//  Everything is fetched + parsed once per path and torn down on change, so a
//  fast click through a folder never leaves a stale render or a live pdf doc.
// ═══════════════════════════════════════════════════════════════════════════

type OfficeKind = 'pdf' | 'document' | 'spreadsheet';

export const OFFICE_PREVIEW_EXTS = new Set([
  'pdf', 'docx', 'dotx', 'docm', 'xlsx', 'xls', 'xlsm', 'ods',
]);

export function officePreviewKind(ext: string): OfficeKind | null {
  const e = (ext || '').toLowerCase();
  if (!OFFICE_PREVIEW_EXTS.has(e)) return null;
  if (e === 'pdf') return 'pdf';
  if (e === 'docx' || e === 'dotx' || e === 'docm') return 'document';
  return 'spreadsheet';
}

// Render only the leading slice of a document/spreadsheet so a huge file doesn't
// peg the preview pane; the caption + "Open" affordances in the host stay intact.
const MAX_DOC_CHARS = 6000;

const KIND_ICON: Record<OfficeKind, React.ReactNode> = {
  pdf: <FileText size={13} />,
  document: <FileText size={13} />,
  spreadsheet: <Table2 size={13} />,
};

const KIND_LABEL: Record<OfficeKind, string> = {
  pdf: 'PDF',
  document: 'Document',
  spreadsheet: 'Spreadsheet',
};

interface Props {
  path: string;
  ext: string;
  size?: number;
}

// Don't drag a huge package through fetch + parse just to glance at it in a side
// pane; the full canvas opens it properly. 80 MB clears typical decks/docs.
const MAX_PREVIEW_BYTES = 80 * 1024 * 1024;

export const OfficeMiniPreview: React.FC<Props> = ({ path, ext, size }) => {
  const kind = officePreviewKind(ext);
  const [status, setStatus] = useState<'loading' | 'ready' | 'error'>('loading');
  const [pdfUrl, setPdfUrl] = useState<string>('');
  const [html, setHtml] = useState<string>('');
  const [docFace, setDocFace] = useState<string>('');
  const [err, setErr] = useState<string>('');
  // Bumped per path so a superseded async render can't paint over the current one.
  const seqRef = useRef(0);

  useEffect(() => {
    if (!kind) return;
    const seq = ++seqRef.current;
    setStatus('loading');
    setErr('');
    setPdfUrl('');
    setHtml('');
    setDocFace('');

    if (size && size > MAX_PREVIEW_BYTES) {
      setErr('File too large to preview — open it to view.');
      setStatus('error');
      return;
    }

    let disposed = false;
    const alive = () => !disposed && seq === seqRef.current;

    (async () => {
      try {
        if (kind === 'pdf') {
          const buf = await fetchBinary(path);
          if (!alive()) return;
          ensurePdfWorker();
          const doc = await pdfjsLib.getDocument({ data: new Uint8Array(buf) }).promise;
          const page = await doc.getPage(1);
          const vp1 = page.getViewport({ scale: 1 });
          const scale = Math.min(2.5, 760 / (vp1.width || 1));
          const viewport = page.getViewport({ scale });
          const canvas = document.createElement('canvas');
          canvas.width = Math.max(1, Math.round(viewport.width));
          canvas.height = Math.max(1, Math.round(viewport.height));
          const ctx = canvas.getContext('2d');
          if (!ctx) throw new Error('no 2d context');
          await page.render({ canvasContext: ctx, viewport }).promise;
          const url = canvas.toDataURL('image/png');
          try { await doc.cleanup(); } catch { /* best-effort */ }
          if (!alive()) return;
          setPdfUrl(url);
          setStatus('ready');
          return;
        }

        if (kind === 'document') {
          const rich = await importDocumentRich(path);
          if (!alive()) return;
          setHtml(DOMPurify.sanitize(rich.html.slice(0, MAX_DOC_CHARS)));
          setDocFace(rich.theme?.fontFace || '');
          setStatus('ready');
          return;
        }

        if (kind === 'spreadsheet') {
          const master = await importSpreadsheet(path);
          if (!alive()) return;
          const first = parseSheets(master)[0];
          const wb = XLSX.read((first?.csv || ''), { type: 'string' });
          const ws = wb.Sheets[wb.SheetNames[0]] || {};
          const table = XLSX.utils.sheet_to_html(ws, { header: '', footer: '' });
          setHtml(DOMPurify.sanitize(table));
          setStatus('ready');
          return;
        }
      } catch (e: any) {
        if (!alive()) return;
        setErr(String(e?.message || e || 'Preview unavailable'));
        setStatus('error');
      }
    })();

    return () => { disposed = true; };
  }, [path, kind, size]);

  if (!kind) {
    return <div className="office-mini-empty">Preview unavailable</div>;
  }

  return (
    <div className="office-mini">
      <div className="office-mini-tag">
        {KIND_ICON[kind]}
        <span>{KIND_LABEL[kind]}</span>
      </div>

      {status === 'loading' && (
        <div className="office-mini-status">
          <Loader2 size={15} className="spin" />
          <span>Rendering preview…</span>
        </div>
      )}

      {status === 'error' && (
        <div className="office-mini-status error">
          <AlertTriangle size={15} />
          <span>{err}</span>
        </div>
      )}

      {status === 'ready' && (
        <>
          {kind === 'pdf' && pdfUrl && (
            <div className="office-mini-scroll">
              <img src={pdfUrl} alt="PDF preview" className="office-mini-pdf" />
            </div>
          )}
          {kind === 'spreadsheet' && (
            <div
              className="office-mini-scroll office-mini-table"
              dangerouslySetInnerHTML={{ __html: html }}
            />
          )}
          {kind === 'document' && (
            <div
              className="office-mini-scroll office-mini-doc"
              style={docFace ? { fontFamily: `${docFace}, serif` } : undefined}
              dangerouslySetInnerHTML={{ __html: html }}
            />
          )}
        </>
      )}
    </div>
  );
};
