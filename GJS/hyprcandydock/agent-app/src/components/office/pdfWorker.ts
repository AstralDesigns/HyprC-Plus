/**
 * pdfWorker.ts — single, lazy owner of the inlined pdf.js worker port.
 *
 * Both PdfCanvas (full reader) and the lightweight file previews need a pdf.js
 * worker. Assigning `GlobalWorkerOptions.workerPort` twice would spin up a second
 * worker for no reason, so the port is created once here and every consumer calls
 * ensurePdfWorker() before getDocument(). The worker is bundled inline (`?worker&
 * inline`) so it loads on the app's loopback origin without a separate asset.
 */
import * as pdfjsLib from 'pdfjs-dist';
import PdfWorker from 'pdfjs-dist/build/pdf.worker.min.mjs?worker&inline';

let started = false;

/** Create the shared pdf.js worker port once, app-wide. */
export function ensurePdfWorker(): void {
  if (started) return;
  pdfjsLib.GlobalWorkerOptions.workerPort = new PdfWorker();
  started = true;
}

export { pdfjsLib };
