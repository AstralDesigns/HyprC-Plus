// fileOps.ts — shared copy/move helpers for the Sidebar (Files + Project tabs)
// and the Header tab context menus. Both entry points let the user copy or move
// files/folders into a destination picked through the workspace folder dialog.
//
// A plain `cp -R src dest` silently NESTS a same-named folder (dest/name/name) and
// a plain `mv`/`cp` silently overwrites a same-named file — surprising, lossy
// behaviour for a GUI. So we (1) detect what already exists at the destination
// before touching anything, so the caller can confirm a merge/replace, and (2) run
// commands that actually merge folder contents and replace files, the way a real
// file manager does. Nothing here is destructive until the caller confirms.
import { bridge } from '../bridge';

export const shellQuote = (value: string): string => `'${value.replace(/'/g, `'\\''`)}'`;

/** Minimal shape we need about an item being copied or moved. */
export interface OpEntry {
  path: string;
  isDir: boolean;
  name: string;
}

/** One name collision at the destination. */
export interface CopyMoveConflict {
  name: string;
  /** The destination already holds a FOLDER with this name → contents merge. */
  kind: 'merge' | 'replace';
}

const stripTrailing = (p: string) => p.replace(/\/+$/, '');
const baseName = (p: string) => stripTrailing(p).split('/').pop() || p;

/**
 * List which of `entries` would collide with something already in `dest`. A
 * collision against a directory is a merge; against a file is a replace. Returns
 * [] when the destination can't be listed (treated as "no conflicts").
 */
export async function detectCopyMoveConflicts(entries: OpEntry[], dest: string): Promise<CopyMoveConflict[]> {
  if (!entries.length) return [];
  let listing: Array<{ name: string; isDir: boolean }> = [];
  try {
    listing = await bridge.listDirectory(stripTrailing(dest));
  } catch {
    return [];
  }
  const existing = new Map(listing.map((e) => [e.name, e.isDir]));
  const out: CopyMoveConflict[] = [];
  for (const en of entries) {
    const base = baseName(en.path);
    if (base && existing.has(base)) {
      out.push({ name: base, kind: existing.get(base) ? 'merge' : 'replace' });
    }
  }
  return out;
}

/**
 * Copy or move `entries` into `dest`, merging same-named folders and replacing
 * same-named files. Runs sequentially so a failure on one item doesn't corrupt
 * the batch's ordering. Assumes the caller already confirmed any conflicts.
 */
export async function runCopyMove(action: 'copy' | 'move', entries: OpEntry[], dest: string): Promise<void> {
  const d = stripTrailing(dest);
  for (const en of entries) {
    const src = stripTrailing(en.path);
    const target = `${d}/${baseName(en.path)}`;
    if (en.isDir) {
      // Merge folder contents into target (cp -R of the whole dir would nest it).
      await bridge.execCommand(
        `mkdir -p ${shellQuote(target)} && cp -aR ${shellQuote(src + '/.')} ${shellQuote(target)}/` +
          (action === 'move' ? ` && rm -rf -- ${shellQuote(src)}` : ''),
      );
    } else {
      await bridge.execCommand(`${action === 'copy' ? 'cp -f' : 'mv -f'} ${shellQuote(src)} ${shellQuote(target)}`);
    }
  }
}
