import { useEffect, useState } from 'react';

// ═══════════════════════════════════════════════════════════════════════════
//  systemFonts.ts — enumerate the fonts actually installed on the host so the
//  Docs / PPT font pickers list what the user has (TTF/OTF/etc.), not just a
//  fixed set. Uses the Chromium Local Font Access API (`queryLocalFonts`) when
//  available; it needs a user gesture + the "local-fonts" permission, so callers
//  trigger `loadSystemFonts()` from an open/click. When the API is missing (older
//  QtWebEngine builds) we degrade to a curated cross-platform fallback list so the
//  picker is always useful. Results are cached module-wide.
// ═══════════════════════════════════════════════════════════════════════════

// Sensible defaults that exist on most Linux/Windows/macOS systems, always shown
// even before (or instead of) a live enumeration.
export const FALLBACK_FONTS: string[] = [
  'Calibri', 'Carlito', 'Arial', 'Liberation Sans', 'Helvetica', 'Verdana',
  'Tahoma', 'Trebuchet MS', 'Segoe UI', 'Ubuntu', 'Noto Sans', 'DejaVu Sans',
  'Georgia', 'Times New Roman', 'Liberation Serif', 'PT Serif', 'Garamond',
  'Courier New', 'Consolas', 'Liberation Mono', 'JetBrains Mono', 'Fira Code',
  'Comic Sans MS', 'Impact',
];

interface FontDataLike { family: string; fullName?: string; postscriptName?: string; style?: string }
type QueryFn = () => Promise<FontDataLike[]>;

// Deduped, alphabetically sorted list of installed font families, or null if the
// API is unavailable / permission was denied.
let cache: string[] | null = null;
let inflight: Promise<string[] | null> | null = null;

export function canQueryLocalFonts(): boolean {
  return typeof (window as any).queryLocalFonts === 'function';
}

/** Enumerate installed families via the Local Font Access API (cached). */
export function loadSystemFonts(): Promise<string[] | null> {
  if (cache) return Promise.resolve(cache);
  if (inflight) return inflight;
  const q = (window as any).queryLocalFonts as QueryFn | undefined;
  if (typeof q !== 'function') return Promise.resolve(null);
  inflight = (async () => {
    try {
      const fonts = await q();
      const set = new Set<string>();
      for (const f of fonts) if (f?.family) set.add(f.family);
      const list = [...set].sort((a, b) => a.localeCompare(b));
      cache = list.length ? list : null;
      return cache;
    } catch {
      // Permission denied or unsupported — leave the fallback in place.
      return null;
    } finally {
      inflight = null;
    }
  })();
  return inflight;
}

/** Merge installed families (if loaded) with the curated fallback, deduped. */
export function buildFontList(system: string[] | null): string[] {
  const set = new Set<string>(FALLBACK_FONTS);
  for (const f of system || []) set.add(f);
  return [...set].sort((a, b) => a.localeCompare(b));
}

/** A family name → CSS font-family stack (quote names with spaces, add a hint). */
export function fontFamilyStack(family: string): string {
  const needsQuote = /[^A-Za-z0-9-]/.test(family);
  const quoted = needsQuote ? `'${family.replace(/'/g, '')}'` : family;
  return `${quoted}, sans-serif`;
}

/**
 * React hook: starts with the fallback list, lazily upgrades to include real
 * system fonts the first time `refresh()` is called from a user gesture (e.g.
 * when the font dropdown opens).
 */
export function useFontFamilies(): { fonts: string[]; refresh: () => void } {
  const [fonts, setFonts] = useState<string[]>(() => buildFontList(null));
  const refresh = () => {
    void loadSystemFonts().then((sys) => { if (sys) setFonts(buildFontList(sys)); });
  };
  // Best-effort eager load too (no-op when the API is absent / not permitted).
  useEffect(() => { refresh(); }, []);
  return { fonts, refresh };
}
