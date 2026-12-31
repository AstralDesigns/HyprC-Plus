/**
 * officeTypes.ts — zero-dependency office format helpers.
 *
 * Kept separate from officeInterop.ts / OfficeMiniPreview.tsx so callers like
 * store.ts, Sidebar.tsx, and WorkspaceFileDialog.tsx can detect office/PDF
 * extensions and encode/decode plain-text masters without eagerly pulling
 * SheetJS (xlsx), mammoth, JSZip, or pdf.js into the main JS bundle.
 */

export type OfficePreviewKind = 'pdf' | 'document' | 'spreadsheet';

export const OFFICE_PREVIEW_EXTS = new Set([
  'pdf', 'docx', 'dotx', 'docm', 'xlsx', 'xls', 'xlsm', 'ods',
]);

export function officePreviewKind(ext: string): OfficePreviewKind | null {
  const e = (ext || '').toLowerCase();
  if (!OFFICE_PREVIEW_EXTS.has(e)) return null;
  if (e === 'pdf') return 'pdf';
  if (e === 'docx' || e === 'dotx' || e === 'docm') return 'document';
  return 'spreadsheet';
}

const BINARY_DOC = ['docx', 'dotx', 'docm'];
const BINARY_SHEET = ['xlsx', 'xls', 'xlsm', 'ods'];

export function isBinaryOfficePath(path: string | undefined, kind: 'document' | 'spreadsheet'): boolean {
  if (!path) return false;
  const ext = path.toLowerCase().split('.').pop() || '';
  return kind === 'document' ? BINARY_DOC.includes(ext) : BINARY_SHEET.includes(ext);
}

export function arrayBufferToBase64(buf: ArrayBuffer): string {
  const bytes = new Uint8Array(buf);
  let binary = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode.apply(null, Array.from(bytes.subarray(i, i + chunk)) as any);
  }
  return btoa(binary);
}

export function wordHtmlDocument(bodyHtml: string): string {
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

export function encodeOfficeText(kind: 'document' | 'spreadsheet', master: string): string {
  return kind === 'document' ? wordHtmlDocument(master) : master;
}

export function decodeOfficeText(kind: 'document' | 'spreadsheet', raw: string): string {
  if (kind !== 'document') return raw;
  const m = raw.match(/<body[^>]*>([\s\S]*?)<\/body>/i);
  return (m ? m[1] : raw).trim();
}
