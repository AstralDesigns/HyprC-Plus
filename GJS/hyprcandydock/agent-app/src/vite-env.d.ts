/// <reference types="vite/client" />

declare module '*.wasm?url' {
  const url: string;
  export default url;
}

// html-docx-js ships no TypeScript definitions. Its API converts an HTML
// string into a Word-compatible Blob (.doc/.docx that Word, WPS and LibreOffice
// all open).
declare module 'html-docx-js' {
  export function asBlob(
    html: string | { data: string; type?: string },
    options?: { orientation?: 'portrait' | 'landscape'; margins?: Record<string, number> },
  ): Blob;
  const _default: { asBlob: typeof asBlob };
  export default _default;
}

declare module 'html-docx-js/dist/html-docx' {
  export function asBlob(
    html: string | { data: string; type?: string },
    options?: { orientation?: 'portrait' | 'landscape'; margins?: Record<string, number> },
  ): Blob;
  const _default: { asBlob: typeof asBlob };
  export default _default;
}

// mammoth ships no bundled types; we only use the browser build for docx->HTML.
declare module 'mammoth/mammoth.browser' {
  export function convertToHtml(input: {
    arrayBuffer: ArrayBuffer;
  }): Promise<{ value: string; messages: Array<{ type: string; message: string }> }>;
  const _default: { convertToHtml: typeof convertToHtml };
  export default _default;
}
