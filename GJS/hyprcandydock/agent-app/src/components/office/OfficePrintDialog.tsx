import React, { useCallback, useEffect, useState } from 'react';
import { createPortal } from 'react-dom';
import { Printer, Loader2, RefreshCw, Sparkles, AlertTriangle, CheckCircle2 } from 'lucide-react';
import { bridge } from '../../bridge';
import { type PrintRequest } from '../../store';
import { officePrintHtml, type OfficeKind } from './officeInterop';
import { pushToComposer } from './officeAgent';
import { OfficeSelect, OfficeToggle, OfficeNumberField } from './officeControls';

// ═══════════════════════════════════════════════════════════════════════════
//  OfficePrintDialog.tsx — a fully in-app Linux print dialog on top of CUPS
//  (repo-installed, driven via `lpstat` / `lp` through the host's exec_command
//  bridge — QtWebEngine's native print path is unavailable). It enumerates the
//  real queues and the system default, then exposes the CUPS options users
//  actually need (copies, orientation, duplex, color mode, media, pages-per-
//  sheet, page range, fit-to-page) and submits with `lp`, surfacing the job id.
//  PDF panes print their on-disk file; the office panes have their text master
//  rendered to neutral-paper HTML and converted to PDF when a converter
//  (libreoffice / soffice / wkhtmltopdf) is present, else sent as HTML. An
//  "Ask agent" affordance routes print-prep help through the chat panel.
// ═══════════════════════════════════════════════════════════════════════════

const shq = (s: string) => `'${String(s).replace(/'/g, `'\\''`)}'`;

// Best-effort HTML -> PDF conversion so office content prints like a document.
const CONVERT =
  'if command -v libreoffice >/dev/null 2>&1; then libreoffice --headless --convert-to pdf --outdir /tmp "$SRC" >/dev/null 2>&1 || true; '
  + 'elif command -v soffice >/dev/null 2>&1; then soffice --headless --convert-to pdf --outdir /tmp "$SRC" >/dev/null 2>&1 || true; '
  + 'elif command -v wkhtmltopdf >/dev/null 2>&1; then wkhtmltopdf "$SRC" "$BASE.pdf" >/dev/null 2>&1 || true; fi; '
  + 'if [ -f "$BASE.pdf" ]; then SRC="$BASE.pdf"; fi';

interface PrinterInfo { name: string; uri?: string; state?: string }

// Paper aspect ratios (long side / short side) for the live page preview.
const MEDIA_ASPECT: Record<string, number> = { A3: 1.4142, A4: 1.4142, A5: 1.4142, Letter: 1.2941, Legal: 1.7143 };
const MEDIA_LABEL: Record<string, string> = { default: 'Device default', A3: 'A3', A4: 'A4', A5: 'A5', Letter: 'Letter', Legal: 'Legal' };

export const OfficePrintDialog: React.FC<{ initialRequest?: PrintRequest | null }> = ({ initialRequest = null }) => {
  const [req, setReq] = useState<PrintRequest | null>(initialRequest);
  const [printers, setPrinters] = useState<PrinterInfo[]>([]);
  const [printer, setPrinter] = useState('');
  const [scanning, setScanning] = useState(false);
  const [scanError, setScanError] = useState('');

  const [copies, setCopies] = useState(1);
  const [orientation, setOrientation] = useState('portrait');
  const [duplex, setDuplex] = useState('none');
  const [colorMode, setColorMode] = useState('color');
  const [media, setMedia] = useState('default');
  const [numberUp, setNumberUp] = useState(1);
  const [fromPage, setFromPage] = useState('');
  const [toPage, setToPage] = useState('');
  const [pageSet, setPageSet] = useState<'all' | 'odd' | 'even'>('all');
  const [collate, setCollate] = useState(true);
  const [fitToPage, setFitToPage] = useState(false);

  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState<{ ok: boolean; msg: string } | null>(null);

  const scan = useCallback(async () => {
    setScanning(true);
    setScanError('');
    try {
      const r = await bridge.execCommand('lpstat -p 2>&1; echo __DEF__; lpstat -d 2>&1', '/tmp');
      const out = r.stdout || '';
      const [pPart, dPart] = out.split('__DEF__');
      const found: PrinterInfo[] = [];
      for (const line of (pPart || '').split('\n')) {
        const m = line.match(/^printer\s+(\S+)/);
        if (m && !found.some((f) => f.name === m[1])) found.push({ name: m[1], state: /idle|processing/i.test(line) ? 'ready' : 'busy' });
      }
      const dm = (dPart || '').match(/default destination:\s*(\S+)/);
      const def = dm?.[1];
      setPrinters(found);
      setPrinter((prev) => (prev && found.some((f) => f.name === prev) ? prev : (def && found.some((f) => f.name === def) ? def : found[0]?.name || '')));
      if (!found.length) {
        setScanError((r.stderr || '').includes('No destinations') || true
          ? 'No CUPS printers found. Add a queue with system-config-printer or `lpadmin`, or start CUPS with `systemctl start cups`.'
          : 'No CUPS printers found.');
      }
    } catch (e: any) {
      setScanError(`Could not query CUPS: ${e?.message || e}`);
    } finally {
      setScanning(false);
    }
  }, []);

  useEffect(() => {
    const onReq = (e: Event) => {
      const detail = (e as CustomEvent<PrintRequest>).detail;
      if (!detail) return;
      setReq(detail);
      setResult(null);
      setCopies(1); setOrientation('portrait'); setDuplex('none'); setColorMode('color');
      setMedia('default'); setNumberUp(1); setFromPage(''); setToPage(''); setPageSet('all'); setCollate(true); setFitToPage(false);
    };
    window.addEventListener('office:print', onReq);
    return () => window.removeEventListener('office:print', onReq);
  }, []);

  useEffect(() => {
    if (initialRequest) setReq(initialRequest);
  }, [initialRequest]);

  useEffect(() => { if (req) void scan(); /* eslint-disable-next-line */ }, [req !== null]);

  // Escape closes the dialog (click-away already handled on the overlay); no X button.
  useEffect(() => {
    if (!req) return;
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setReq(null); };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [req]);

  if (!req) return null;

  const close = () => setReq(null);

  const buildOpts = (): string[] => {
    const opts: string[] = [`-n ${Math.max(1, Math.min(999, copies || 1))}`];
    opts.push(`-o orientation-requested=${orientation === 'landscape' ? 4 : 3}`);
    if (duplex === 'long') opts.push('-o sides=two-sided-long-edge');
    else if (duplex === 'short') opts.push('-o sides=two-sided-short-edge');
    opts.push(`-o print-color-mode-standard=${colorMode}`);
    if (media !== 'default') opts.push(`-o media=${media}`);
    if (numberUp > 1) opts.push(`-o number-up=${numberUp}`);
    opts.push(`-o collate=${collate ? 'true' : 'false'}`);
    if (pageSet === 'odd') opts.push('-o page-set=odd');
    else if (pageSet === 'even') opts.push('-o page-set=even');
    if (fromPage) opts.push(`-o page-from=${parseInt(fromPage, 10) || 1}`);
    if (toPage) opts.push(`-o page-to=${parseInt(toPage, 10) || 1}`);
    if (fitToPage) opts.push('-o fit-to-page');
    return opts;
  };

  const submit = async () => {
    if (!printer) return;
    setBusy(true);
    setResult(null);
    try {
      const opts = buildOpts();
      const lpCmd = `lp -d ${shq(printer)} ${opts.join(' ')} "$SRC"`;
      let script: string;
      if (req.kind === 'pdf') {
        if (!req.path) throw new Error('No PDF file path to print.');
        script = `SRC=${shq(req.path)}\n${lpCmd}`;
      } else {
        const html = officePrintHtml(req.kind as OfficeKind, req.master || '', req.title);
        const ts = Date.now();
        const base = `/tmp/hyprcandy-print-${ts}`;
        const wr = await bridge.writeFile(`${base}.html`, html);
        if (!wr?.success) throw new Error('Could not write the temporary print file.');
        script = `SRC=${shq(`${base}.html`)}\nBASE=${shq(base)}\n${CONVERT}\n${lpCmd}`;
      }
      const r = await bridge.execCommand(script, '/tmp');
      const ok = r.exitCode === 0;
      const msg = (r.stdout || r.stderr || (ok ? 'Print job submitted.' : 'Failed to submit the print job.')).trim();
      setResult({ ok, msg });
    } catch (e: any) {
      setResult({ ok: false, msg: e?.message || String(e) });
    } finally {
      setBusy(false);
    }
  };

  const askAgent = () => {
    pushToComposer(
      `Help me get "${req.title}" ready to print on ${printer || 'a CUPS printer'}: check page breaks, margins and overall length, and suggest a print-friendly layout.`,
    );
  };

  return createPortal(
    <div className="agent-dialog-overlay office-print-overlay" onPointerDown={close}>
      <div className="agent-dialog office-print-dialog" onPointerDown={(e) => e.stopPropagation()}>
        <div className="agent-dialog-title office-print-title">
          <span className="office-print-title-ic"><Printer size={15} /></span>
          Print
          <span className="office-print-subtitle">{req.title}</span>
        </div>

        <div className="office-print-body">
          <div className="office-print-row">
            <label className="office-print-label">Printer</label>
            <div className="office-print-field">
              <OfficeSelect
                width={260}
                value={printer}
                placeholder={scanning ? 'Scanning…' : (printers.length ? 'Select printer' : 'No printers')}
                options={printers.map((p) => ({ value: p.name, label: p.name, hint: p.state }))}
                onChange={setPrinter}
              />
              <button type="button" className="office-icon-btn" title="Re-scan CUPS queues" disabled={scanning} onClick={() => void scan()}>
                {scanning ? <Loader2 size={14} className="office-spin" /> : <RefreshCw size={14} />}
              </button>
            </div>
          </div>
          {scanError && <div className="office-print-warn"><AlertTriangle size={13} /> {scanError}</div>}

          <div className="office-print-grid">
            <div className="office-print-cell">
              <label className="office-print-label">Copies</label>
              <OfficeNumberField width={90} min={1} max={999} value={String(copies)}
                onChange={(v) => setCopies(Math.max(1, parseInt(v || '1', 10)))} />
            </div>
            <div className="office-print-cell">
              <label className="office-print-label">Orientation</label>
              <OfficeSelect width={150} value={orientation}
                options={[{ value: 'portrait', label: 'Portrait' }, { value: 'landscape', label: 'Landscape' }]}
                onChange={setOrientation} />
            </div>
            <div className="office-print-cell">
              <label className="office-print-label">Duplex</label>
              <OfficeSelect width={150} value={duplex}
                options={[
                  { value: 'none', label: 'Single-sided' },
                  { value: 'long', label: 'Long edge' },
                  { value: 'short', label: 'Short edge' },
                ]}
                onChange={setDuplex} />
            </div>
            <div className="office-print-cell">
              <label className="office-print-label">Color</label>
              <OfficeSelect width={150} value={colorMode}
                options={[{ value: 'color', label: 'Color' }, { value: 'gray', label: 'Grayscale' }]}
                onChange={setColorMode} />
            </div>
            <div className="office-print-cell">
              <label className="office-print-label">Paper size</label>
              <OfficeSelect width={150} value={media}
                options={[
                  { value: 'default', label: 'Device default' }, { value: 'A4', label: 'A4' },
                  { value: 'Letter', label: 'Letter' }, { value: 'A3', label: 'A3' },
                  { value: 'A5', label: 'A5' }, { value: 'Legal', label: 'Legal' },
                ]}
                onChange={setMedia} />
            </div>
            <div className="office-print-cell">
              <label className="office-print-label">Pages per sheet</label>
              <OfficeSelect width={150} value={String(numberUp)}
                options={[
                  { value: '1', label: '1' }, { value: '2', label: '2' },
                  { value: '4', label: '4' }, { value: '6', label: '6' },
                ]}
                onChange={(v) => setNumberUp(parseInt(v, 10) || 1)} />
            </div>
            <div className="office-print-cell">
              <label className="office-print-label">Subset</label>
              <OfficeSelect width={150} value={pageSet}
                options={[
                  { value: 'all', label: 'All pages' },
                  { value: 'odd', label: 'Odd pages' },
                  { value: 'even', label: 'Even pages' },
                ]}
                onChange={(v) => setPageSet(v as 'all' | 'odd' | 'even')} />
            </div>
            <div className="office-print-cell">
              <label className="office-print-label">Collate</label>
              <OfficeToggle checked={collate} onChange={setCollate} label={collate ? 'Collated (1,2,3)' : 'Uncollated (1,1,1)'} title="Group copies page-by-page or sheet-by-sheet" />
            </div>
          </div>

          <div className="office-print-row">
            <label className="office-print-label">Pages</label>
            <div className="office-print-field office-print-range">
              <OfficeNumberField width={84} min={1} max={99999} placeholder="from" value={fromPage} onChange={setFromPage} />
              <span className="office-print-dash">–</span>
              <OfficeNumberField width={84} min={1} max={99999} placeholder="to" value={toPage} onChange={setToPage} />
              <OfficeToggle checked={fitToPage} onChange={setFitToPage} label="Fit to page" title="Scale each page to fit the paper" />
            </div>
          </div>

          {(() => {
            const portrait = orientation !== 'landscape';
            const aspect = MEDIA_ASPECT[media] ?? 1.4142;
            const base = 132; // long side, px
            const pageW = portrait ? Math.round(base / aspect) : base;
            const pageH = portrait ? base : Math.round(base / aspect);
            const cols = numberUp >= 4 ? 2 : 1;
            const rowsN = numberUp >= 6 ? 3 : numberUp >= 2 ? 2 : 1;
            const cellW = Math.floor((pageW - 8 - (cols - 1) * 4) / cols);
            const cellH = Math.floor((pageH - 8 - (rowsN - 1) * 4) / rowsN);
            const cells = Array.from({ length: numberUp });
            return (
              <div className="office-print-preview">
                <div className="office-print-preview-page" style={{ width: pageW + 12, height: pageH + 12 }}>
                  <div className="office-print-preview-grid" style={{ gridTemplateColumns: `repeat(${cols}, 1fr)`, gridTemplateRows: `repeat(${rowsN}, 1fr)` }}>
                    {cells.map((_, i) => (
                      <div key={i} className="office-print-preview-cell" style={{ width: cellW, height: cellH }}>
                        {numberUp === 1 && (
                          <>
                            <div className="office-print-preview-h" />
                            <div className="office-print-preview-ln" style={{ width: '90%' }} />
                            <div className="office-print-preview-ln" style={{ width: '96%' }} />
                            <div className="office-print-preview-ln" style={{ width: '78%' }} />
                            <div className="office-print-preview-ln" style={{ width: '92%' }} />
                            <div className="office-print-preview-ln" style={{ width: '60%' }} />
                          </>
                        )}
                        {numberUp > 1 && <div className="office-print-preview-mini" />}
                      </div>
                    ))}
                  </div>
                </div>
                <div className="office-print-preview-meta">
                  <span className="office-print-preview-title">{req.title}</span>
                  <span className="office-print-preview-tag">{portrait ? 'Portrait' : 'Landscape'}</span>
                  <span className="office-print-preview-tag">{MEDIA_LABEL[media] || media}</span>
                  <span className="office-print-preview-tag">{numberUp} / sheet</span>
                  {pageSet !== 'all' && <span className="office-print-preview-tag">{pageSet === 'odd' ? 'Odd' : 'Even'} pages</span>}
                  {(fromPage || toPage) && <span className="office-print-preview-tag">Pages {fromPage || '1'}–{toPage || 'last'}</span>}
                  {fitToPage && <span className="office-print-preview-tag is-fit">Fit to page</span>}
                  <span className="office-print-preview-pageno">Page 1{numberUp > 1 ? ` · ${numberUp}-up` : ''}</span>
                </div>
              </div>
            );
          })()}

          {result && (
            <div className={`office-print-result${result.ok ? ' is-ok' : ' is-err'}`}>
              {result.ok ? <CheckCircle2 size={14} /> : <AlertTriangle size={14} />}
              <span className="office-print-result-msg">{result.msg}</span>
            </div>
          )}
        </div>

        <div className="agent-dialog-actions office-print-actions">
          <button type="button" className="office-icon-btn office-print-agent" onClick={askAgent}>
            <Sparkles size={13} /> Ask agent to prep
          </button>
          <span className="office-statusbar-spacer" />
          <button type="button" className="agent-dialog-btn" onClick={close}>Cancel</button>
          <button type="button" className="agent-dialog-btn agent-dialog-primary" disabled={!printer || busy} onClick={() => void submit()}>
            {busy ? <><Loader2 size={13} className="office-spin" /> Printing…</> : <><Printer size={13} /> Print</>}
          </button>
        </div>
      </div>
    </div>,
    document.body,
  );
};
