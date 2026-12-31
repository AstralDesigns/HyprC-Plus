import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import {
  Folder,
  FolderOpen,
  File,
  FileText,
  FileCode2,
  Image as ImageIcon,
  Film,
  Music,
  Home,
  Monitor,
  Download,
  HardDrive,
  ChevronRight,
  ChevronDown,
  ChevronUp,
  ArrowLeft,
  ArrowUp,
  Eye,
  EyeOff,
  Search,
  Check,
  Loader2,
  Edit3,
  FolderRoot,
} from 'lucide-react';
import { bridge } from '../bridge';
import { getStore, setStore, storeActions, useStoreSelector } from '../store';
import { getMediaUrl } from '../utils/media';
import { officePreviewKind } from './office/officeTypes';

const OfficeMiniPreview = React.lazy(() => import('./office/OfficeMiniPreview').then(m => ({ default: m.OfficeMiniPreview })));

export interface WorkspaceFileDialogOptions {
  title?: string;
  directory?: boolean;
  save?: boolean;
  suggestedName?: string;
  currentFolder?: string;
  // Which view launched the picker, so closing it can hand the keyboard cursor
  // back there instead of dropping it on <body>. 'composer' refocuses the chat
  // input, 'sidebar' refocuses the active Files/Project tree; anything else
  // falls back to whichever element held focus when the picker opened.
  origin?: 'composer' | 'sidebar' | 'editor';
}

interface PendingDialog {
  options: WorkspaceFileDialogOptions;
  resolve: (result: string | null) => void;
}

type DialogListener = (req: PendingDialog | null) => void;
let _listener: DialogListener | null = null;

export function requestWorkspaceFileDialog(
  options: WorkspaceFileDialogOptions = {},
): Promise<string | null> | null {
  if (!_listener) return null;
  return new Promise<string | null>((resolve) => {
    _listener?.({ options, resolve });
  });
}

export function getWorkspaceHomeDir(): string {
  return (window as any).__hyprcandyHome || '/home';
}

interface DirEntry {
  name: string;
  isDir: boolean;
  size: number;
  path: string;
}

interface StorageDevice {
  name: string;
  label: string;
  fstype: string;
  mountpoint: string | null;
  size: string;
  hotplug: boolean;
  path: string;
}

type FilterKind = 'all' | 'code' | 'images' | 'media' | 'docs';

const IMAGE_EXTS = new Set(['png', 'jpg', 'jpeg', 'gif', 'webp', 'svg', 'bmp', 'ico']);
const VIDEO_EXTS = new Set(['mp4', 'webm', 'mkv', 'mov', 'avi', 'm4v']);
const AUDIO_EXTS = new Set(['mp3', 'wav', 'ogg', 'flac', 'm4a', 'aac', 'opus']);
const CODE_EXTS = new Set([
  'ts', 'tsx', 'js', 'jsx', 'py', 'rs', 'go', 'c', 'cpp', 'h', 'hpp',
  'qml', 'lua', 'sh', 'bash', 'zsh', 'fish', 'json', 'toml', 'yaml', 'yml',
  'css', 'scss', 'html', 'xml', 'conf', 'ini', 'env', 'nix', 'sql',
]);
const DOC_EXTS = new Set(['md', 'txt', 'rst', 'log', 'csv', 'pdf']);

function extOf(name: string): string {
  const i = name.lastIndexOf('.');
  return i > 0 ? name.slice(i + 1).toLowerCase() : '';
}

function parentOf(dirPath: string): string {
  const clean = dirPath.replace(/\/+$/, '');
  if (!clean || clean === '/') return '/';
  const idx = clean.lastIndexOf('/');
  return idx <= 0 ? '/' : clean.slice(0, idx);
}

function joinPath(dir: string, name: string): string {
  const clean = dir.replace(/\/+$/, '');
  return clean ? `${clean}/${name}` : `/${name}`;
}

// Move a text caret by one word in `text` from `pos` (dir -1 left, +1 right),
// mirroring the browser's Ctrl/Cmd+Arrow word navigation (whitespace-delimited).
function wordBoundary(text: string, pos: number, dir: number): number {
  if (dir < 0) {
    let i = Math.max(0, pos - 1);
    while (i > 0 && /\s/.test(text[i])) i--;
    while (i > 0 && !/\s/.test(text[i - 1])) i--;
    return i;
  }
  let i = pos;
  while (i < text.length && !/\s/.test(text[i])) i++;
  while (i < text.length && /\s/.test(text[i])) i++;
  return i;
}

// Sidebar "Places" + "System" data. Defined at module scope so the rendered
// buttons and the initial keyboard-cursor index (open effect below) share one
// source and can't drift apart.
const USER_PLACE_DEFS: Array<{ label: string; sub: string }> = [
  { label: 'Home', sub: '' },
  { label: 'Desktop', sub: 'Desktop' },
  { label: 'Documents', sub: 'Documents' },
  { label: 'Downloads', sub: 'Downloads' },
  { label: 'Music', sub: 'Music' },
  { label: 'Pictures', sub: 'Pictures' },
  { label: 'Videos', sub: 'Videos' },
];
const SYSTEM_PLACE_DEFS: Array<{ label: string; path: string }> = [
  { label: 'Root (/)', path: '/' },
  { label: '/etc', path: '/etc' },
  { label: '/usr', path: '/usr' },
  { label: '/tmp', path: '/tmp' },
  { label: '/mnt', path: '/mnt' },
];
const USER_PLACE_ICONS: React.ReactNode[] = [
  <Home size={13} />,
  <Monitor size={13} />,
  <FileText size={13} />,
  <Download size={13} />,
  <Music size={13} />,
  <ImageIcon size={13} />,
  <Film size={13} />,
];
const placePath = (home: string, sub: string): string => (sub ? joinPath(home, sub) : home);
// Ordered sidebar place paths (Places then System) — used to map a directory to
// its sidebar row so the panel can open with the current folder focused.
const allPlacePaths = (home: string): string[] => [
  ...USER_PLACE_DEFS.map((p) => placePath(home, p.sub)),
  ...SYSTEM_PLACE_DEFS.map((p) => p.path),
];

function formatSize(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return '';
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  if (bytes < 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  return `${(bytes / (1024 * 1024 * 1024)).toFixed(1)} GB`;
}

function sortEntries(items: Array<{ name: string; isDir: boolean; size: number }>, dir: string): DirEntry[] {
  return (items || [])
    .map((i) => ({
      name: i.name,
      isDir: i.isDir,
      size: i.size,
      path: joinPath(dir, i.name),
    }))
    .sort(
      (a, b) =>
        Number(b.isDir) - Number(a.isDir) ||
        a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' }),
    );
}

function entryMatchesFilter(entry: DirEntry, filterKind: FilterKind, query: string, showHidden: boolean): boolean {
  if (!showHidden && entry.name.startsWith('.')) return false;
  if (query && !entry.name.toLowerCase().includes(query)) return false;
  if (entry.isDir || filterKind === 'all') return true;
  const ext = extOf(entry.name);
  if (filterKind === 'images') return IMAGE_EXTS.has(ext);
  if (filterKind === 'media') return VIDEO_EXTS.has(ext) || AUDIO_EXTS.has(ext);
  if (filterKind === 'code') return CODE_EXTS.has(ext);
  if (filterKind === 'docs') return DOC_EXTS.has(ext);
  return true;
}

function EntryIcon({ entry }: { entry: DirEntry }) {
  if (entry.isDir) return <Folder size={14} color="var(--accent-yellow)" />;
  const ext = extOf(entry.name);
  if (IMAGE_EXTS.has(ext)) return <ImageIcon size={14} color="var(--accent-cyan)" />;
  if (VIDEO_EXTS.has(ext)) return <Film size={14} color="var(--accent-magenta, #c678dd)" />;
  if (AUDIO_EXTS.has(ext)) return <Music size={14} color="var(--accent-green)" />;
  if (CODE_EXTS.has(ext)) return <FileCode2 size={14} color="var(--matugen-primary, #a0c9dc)" />;
  if (DOC_EXTS.has(ext)) return <FileText size={14} color="var(--text-secondary)" />;
  return <File size={14} color="var(--text-muted)" />;
}

export const WorkspaceFileDialog: React.FC = () => {
  const [req, setReq] = useState<PendingDialog | null>(null);
  const [currentDir, setCurrentDir] = useState<string>('');
  const [navHistory, setNavHistory] = useState<string[]>([]);
  const [editingPath, setEditingPath] = useState(false);
  const [pathInput, setPathInput] = useState<string>('');
  const [entries, setEntries] = useState<DirEntry[]>([]);
  const [expanded, setExpanded] = useState<Record<string, DirEntry[]>>({});
  const [loadingFolders, setLoadingFolders] = useState<Record<string, boolean>>({});
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string>('');
  const [selectedEntry, setSelectedEntry] = useState<DirEntry | null>(null);
  // Delete confirmation for the highlighted entry (Delete key), themed via the
  // shared agent-dialog and running the same rm -rf as the Sidebar tree delete.
  const [pendingDelete, setPendingDelete] = useState<DirEntry | null>(null);
  const [fileName, setFileName] = useState<string>('');
  const [filterText, setFilterText] = useState<string>('');
  const [filterKind, setFilterKind] = useState<FilterKind>('all');
  const [filterMenuOpen, setFilterMenuOpen] = useState(false);
  const [showHidden, setShowHidden] = useState(false);
  const [devices, setDevices] = useState<StorageDevice[]>([]);
  const [previewText, setPreviewText] = useState<string>('');
  const [previewLoading, setPreviewLoading] = useState(false);
  const [previewError, setPreviewError] = useState<string>('');
  // Keyboard nav cursor: which region owns the arrows ('sidebar' places/system/
  // partitions vs 'list' folders/files) and the sidebar row index. The list
  // cursor reuses selectedEntry so mouse + keyboard stay in one source of truth.
  const [navFocus, setNavFocus] = useState<'sidebar' | 'list'>('list');
  const [sidebarIdx, setSidebarIdx] = useState(0);

  const nameInputRef = useRef<HTMLInputElement>(null);
  const filterInputRef = useRef<HTMLInputElement>(null);
  const pathEditRef = useRef<HTMLInputElement>(null);
  const breadcrumbsRef = useRef<HTMLDivElement>(null);
  const filterMenuRef = useRef<HTMLDivElement>(null);
  const placesRef = useRef<HTMLElement>(null);
  const listRef = useRef<HTMLDivElement>(null);
  // Element that held focus when the picker opened -- the fallback restore target
  // for call sites that don't declare an origin.
  const returnFocusRef = useRef<HTMLElement | null>(null);

  useEffect(() => {
    _listener = (next) => setReq(next);
    return () => {
      _listener = null;
    };
  }, []);

  const fetchDevices = useCallback(async () => {
    try {
      const res = await bridge.runtimeRequest('/api/storage/list', {}, 'GET');
      setDevices((res?.devices || []) as StorageDevice[]);
    } catch {
      /* runtime offline */
    }
  }, []);

  const visibleDevices = useMemo(() => {
    return devices.filter((dev) => {
      const mp = (dev.mountpoint || '').replace(/\/+$/, '');
      if (
        mp === '/var/tmp' ||
        mp === '/tmp' ||
        mp.startsWith('/var/tmp/') ||
        mp.startsWith('/var/') ||
        mp === '/home' ||
        mp === '/boot' ||
        mp === '/boot/efi' ||
        mp === '/root' ||
        mp === '/srv' ||
        (mp === '' && (dev.name === 'sda2' || dev.path?.includes('sda2')))
      ) {
        return false;
      }
      return true;
    });
  }, [devices]);

  // Directory loads are async host round-trips that can resolve out of order.
  // Without a guard, the initial (cold, slow) load of the start folder can finish
  // AFTER a newer sidebar click and clobber it — which reads as "the first click
  // snaps back to Home and I have to click again." loadSeqRef stamps each request
  // with a generation; only the latest one's result is allowed to mutate state.
  const loadSeqRef = useRef(0);

  const loadDirectory = useCallback(async (targetDir: string, pushHistory = true) => {
    const dir = (targetDir || '').trim() || '/';
    const home = getWorkspaceHomeDir();
    const seq = ++loadSeqRef.current;
    setLoading(true);
    setError('');
    try {
      const items = await bridge.listDirectory(dir);
      if (seq !== loadSeqRef.current) return; // superseded by a newer navigation
      const sorted = sortEntries(items, dir);
      setCurrentDir((prev) => {
        if (pushHistory && prev && prev !== dir) {
          setNavHistory((h) => [...h.slice(-24), prev]);
        }
        return dir;
      });
      setPathInput(dir);
      setEntries(sorted);
      setExpanded({});
    } catch (e: any) {
      if (seq !== loadSeqRef.current) return; // superseded — drop the stale error too
      const msg = String(e?.message || e || 'Failed to list directory');
      const isMissing = msg.includes('ENOENT') || msg.includes('No such file or directory');
      if (isMissing && dir !== home && dir !== '/') {
        try {
          const fallbackItems = await bridge.listDirectory(home);
          if (seq !== loadSeqRef.current) return;
          setCurrentDir(home);
          setPathInput(home);
          setEntries(sortEntries(fallbackItems, home));
          setExpanded({});
          setError('');
          return;
        } catch { /* fall through */ }
      }
      setError(msg);
    } finally {
      // Only clear the spinner if this is still the newest request; a superseded
      // load must not blank the loading state of the one now in flight.
      if (seq === loadSeqRef.current) setLoading(false);
    }
  }, []);

  const dialogShowHidden = useStoreSelector((s) => s.dialogShowHidden);

  useEffect(() => {
    if (!req) return;
    const opts = req.options;
    returnFocusRef.current = (document.activeElement as HTMLElement) || null;
    const home = getWorkspaceHomeDir();
    const st = getStore();
    const sidebarDir = st.sidebarVisible
      ? st.sidebarMode === 'project'
        ? (st.projectPath || '').trim() || home
        : (st.currentPath || '').trim() || home
      : '';
    const startDir = sidebarDir || (opts.currentFolder || '').trim() || home;
    const initialHidden = st.sidebarVisible
      ? st.sidebarMode === 'project'
        ? st.showProjectDotfiles
        : st.showDotfiles
      : false;
    setShowHidden(initialHidden);
    setStore({ dialogShowHidden: initialHidden });
    setNavHistory([]);
    setSelectedEntry(null);
    setNavFocus('list');
    // Pre-position the sidebar keyboard cursor on the folder we actually open to
    // (Home when the start path isn't one of the pinned places), so the panel
    // doesn't launch with nothing focused in the sidebar.
    {
      const placeIdx = allPlacePaths(home).indexOf(startDir);
      setSidebarIdx(placeIdx >= 0 ? placeIdx : 0);
    }
    setFilterText('');
    setFilterKind('all');
    setFilterMenuOpen(false);
    setEditingPath(false);
    setPreviewText('');
    setPreviewError('');
    setFileName(opts.save ? opts.suggestedName || 'untitled.txt' : '');
    void fetchDevices();
    const devTimer = setInterval(() => { void fetchDevices(); }, 4000);
    void loadDirectory(startDir, false);
    const t = setTimeout(() => {
      if (opts.save) {
        nameInputRef.current?.focus();
        nameInputRef.current?.select();
      } else if (opts.directory) {
        // Folder picker (Copy to / Move to): give the sidebar initial focus so the
        // current place is highlighted on open and the first pointer interaction
        // isn't consumed merely establishing focus — that read as "first click
        // jumps to Home, second click works."
        setNavFocus('sidebar');
        placesRef.current?.focus();
      } else {
        // Auto-focus the filter field like the Sidebar search, so typing filters
        // immediately; ArrowDown / Tab hands focus to the file list for nav.
        filterInputRef.current?.focus();
      }
    }, 50);
    return () => {
      clearTimeout(t);
      clearInterval(devTimer);
    };
  }, [req, fetchDevices, loadDirectory]);

  useEffect(() => {
    if (req && dialogShowHidden !== null && dialogShowHidden !== showHidden) {
      setShowHidden(dialogShowHidden);
    }
  }, [req, dialogShowHidden, showHidden]);

  useEffect(() => {
    if (!filterMenuOpen) return;
    const onDown = (e: MouseEvent) => {
      if (filterMenuRef.current && !filterMenuRef.current.contains(e.target as Node)) {
        setFilterMenuOpen(false);
      }
    };
    document.addEventListener('mousedown', onDown);
    return () => document.removeEventListener('mousedown', onDown);
  }, [filterMenuOpen]);

  // Load preview for the currently selected file
  useEffect(() => {
    if (!selectedEntry || selectedEntry.isDir) {
      setPreviewText('');
      setPreviewError('');
      setPreviewLoading(false);
      return;
    }
    const ext = extOf(selectedEntry.name);
    if (IMAGE_EXTS.has(ext) || VIDEO_EXTS.has(ext) || AUDIO_EXTS.has(ext)) {
      setPreviewText('');
      setPreviewError('');
      setPreviewLoading(false);
      return;
    }
    // Office/PDF are rendered by OfficeMiniPreview (real import), not the text
    // sniff — reading a binary as UTF-8 here would only produce garbage.
    if (officePreviewKind(ext)) {
      setPreviewText('');
      setPreviewError('');
      setPreviewLoading(false);
      return;
    }
    if (selectedEntry.size > 512 * 1024 && !CODE_EXTS.has(ext) && !DOC_EXTS.has(ext)) {
      setPreviewText('');
      setPreviewError('Binary or large file — preview skipped');
      setPreviewLoading(false);
      return;
    }
    let cancelled = false;
    setPreviewLoading(true);
    setPreviewError('');
    bridge
      .readFile(selectedEntry.path, 0, 120)
      .then((content) => {
        if (cancelled) return;
        setPreviewText(String(content ?? '').slice(0, 12000));
      })
      .catch((err) => {
        if (cancelled) return;
        setPreviewText('');
        setPreviewError(String(err?.message || err || 'Preview unavailable'));
      })
      .finally(() => {
        if (!cancelled) setPreviewLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [selectedEntry]);

  const toggleExpand = async (entry: DirEntry) => {
    if (!entry.isDir) return;
    if (expanded[entry.path]) {
      setExpanded((prev) => {
        const next = { ...prev };
        delete next[entry.path];
        return next;
      });
      return;
    }
    setLoadingFolders((prev) => ({ ...prev, [entry.path]: true }));
    try {
      const items = await bridge.listDirectory(entry.path);
      setExpanded((prev) => ({ ...prev, [entry.path]: sortEntries(items, entry.path) }));
    } catch {
      /* ignore unreadable nested folder */
    } finally {
      setLoadingFolders((prev) => {
        const next = { ...prev };
        delete next[entry.path];
        return next;
      });
    }
  };

  const handlePartitionClick = async (dev: StorageDevice) => {
    if (dev.mountpoint) {
      setSelectedEntry(null);
      void loadDirectory(dev.mountpoint);
      return;
    }
    if (!dev.hotplug) return;
    try {
      const res = await bridge.runtimeRequest('/api/storage/mount', { device: dev.name });
      if (res?.mountpoint) {
        await fetchDevices();
        setSelectedEntry(null);
        void loadDirectory(res.mountpoint);
      }
    } catch {
      /* mount failed */
    }
  };

  const q = filterText.trim().toLowerCase();
  const filteredTop = useMemo(
    () => entries.filter((e) => entryMatchesFilter(e, filterKind, q, showHidden)),
    [entries, filterKind, q, showHidden],
  );

  const toggleHidden = useCallback(() => {
    const next = !showHidden;
    setShowHidden(next);
    setStore({ dialogShowHidden: next });
    const st = getStore();
    if (st.sidebarVisible) {
      if (st.sidebarMode === 'project') {
        setStore({ showProjectDotfiles: next });
      } else {
        setStore({ showDotfiles: next });
        storeActions.refreshDirectory();
      }
    }
  }, [showHidden]);

  useEffect(() => {
    if (!req) return;
    const onKey = (e: KeyboardEvent) => {
      if ((e.ctrlKey || e.metaKey) && !e.shiftKey && !e.altKey && e.key.toLowerCase() === 'h') {
        e.preventDefault();
        e.stopPropagation();
        toggleHidden();
      }
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
  }, [req, toggleHidden]);

  useEffect(() => {
    if (breadcrumbsRef.current) {
      breadcrumbsRef.current.scrollLeft = breadcrumbsRef.current.scrollWidth;
    }
  }, [currentDir, editingPath]);

  // Keep the keyboard cursor visible: scroll the focused list row / sidebar
  // button into view whenever the cursor moves in that region.
  useEffect(() => {
    if (navFocus !== 'list' || !selectedEntry) return;
    const container = listRef.current;
    if (!container) return;
    const rows = container.querySelectorAll('[data-path]');
    for (const r of Array.from(rows)) {
      if ((r as HTMLElement).dataset.path === selectedEntry.path) {
        (r as HTMLElement).scrollIntoView({ block: 'nearest' });
        break;
      }
    }
  }, [navFocus, selectedEntry]);

  useEffect(() => {
    if (navFocus !== 'sidebar') return;
    const el = placesRef.current?.querySelector('[data-kb="1"]');
    if (el) (el as HTMLElement).scrollIntoView({ block: 'nearest' });
  }, [navFocus, sidebarIdx]);

  // ── Delete prompt ──────────────────────────────────────────────────────
  // Dismiss the prompt and give the keyboard cursor back to the list that
  // opened it, so arrow navigation resumes without an extra click.
  const closeDeletePrompt = () => {
    setPendingDelete(null);
    listRef.current?.focus();
  };

  // rm -rf the confirmed entry then reload the current folder in place (no
  // history push), clearing the cursor if it pointed at the removed item.
  const confirmDelete = async () => {
    const entry = pendingDelete;
    setPendingDelete(null);
    if (!entry) return;
    const sq = (s: string) => `'` + s.replace(/'/g, `'\\''`) + `'`;
    try {
      await bridge.execCommand(`rm -rf -- ${sq(entry.path)}`);
    } catch { /* ignore */ }
    if (selectedEntry?.path === entry.path) setSelectedEntry(null);
    await loadDirectory(currentDir, false);
  };

  // Escape cancels, Enter accepts. Bound on the window in the capture phase
  // because the prompt is portalled into document.body, so it is not an ancestor
  // of the focused element and its own onKeyDown would never fire; stopping the
  // key here also keeps it from reaching the picker's navigation handler below.
  // This hook must stay ABOVE the `if (!req) return null` guard: a hook placed
  // after an early return changes the hook count between renders, and React then
  // throws "Rendered more hooks than during the previous render" (minified #310)
  // the first time the picker opens.
  useEffect(() => {
    if (!pendingDelete) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        closeDeletePrompt();
      } else if (e.key === 'Enter') {
        e.preventDefault();
        e.stopPropagation();
        void confirmDelete();
        closeDeletePrompt();
      }
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pendingDelete]);

  if (!req) return null;

  const opts = req.options;
  const isSave = !!opts.save;
  const isDirMode = !!opts.directory && !isSave;
  const title =
    opts.title ||
    (isSave ? 'Save File As' : isDirMode ? 'Select Folder' : 'Open Files');
  const homeDir = getWorkspaceHomeDir();

  const close = (result: string | null) => {
    const resolve = req.resolve;
    const origin = opts.origin;
    const restore = returnFocusRef.current;
    setStore({ dialogShowHidden: null });
    setReq(null);
    resolve(result);
    // Hand the keyboard back to the view that opened the picker. Deferred past
    // the unmount commit (and past the awaiting caller resuming) so the focus
    // call isn't undone by the dialog leaving the DOM.
    setTimeout(() => {
      if (origin === 'composer') window.dispatchEvent(new CustomEvent('composer_focus'));
      else if (origin === 'sidebar') storeActions.focusSidebar();
      else restore?.focus?.();
    }, 0);
  };

  const confirm = () => {
    if (isSave) {
      const cleanName = fileName.trim();
      if (!cleanName) return;
      const targetDir = selectedEntry?.isDir ? selectedEntry.path : currentDir;
      close(cleanName.startsWith('/') ? cleanName : joinPath(targetDir, cleanName));
      return;
    }
    if (isDirMode) {
      close(selectedEntry?.isDir ? selectedEntry.path : currentDir);
      return;
    }
    if (selectedEntry) {
      if (selectedEntry.isDir) {
        setSelectedEntry(null);
        void loadDirectory(selectedEntry.path);
        return;
      }
      close(selectedEntry.path);
    }
  };

  const handleEntryClick = (entry: DirEntry) => {
    setSelectedEntry(entry);
    if (isSave && !entry.isDir) {
      setFileName(entry.name);
    }
  };

  const handleEntryDoubleClick = (entry: DirEntry) => {
    if (entry.isDir) {
      setSelectedEntry(null);
      setFilterText('');
      void loadDirectory(entry.path);
      return;
    }
    if (!isDirMode) {
      close(entry.path);
    }
  };

  const canConfirm = isSave
    ? fileName.trim().length > 0
    : isDirMode
      ? Boolean(currentDir)
      : Boolean(selectedEntry && !selectedEntry.isDir);

  const breadcrumbs = (() => {
    const parts = currentDir.split('/').filter(Boolean);
    const out: Array<{ label: string; path: string }> = [{ label: '/', path: '/' }];
    let acc = '';
    for (const p of parts) {
      acc += '/' + p;
      out.push({ label: p, path: acc });
    }
    return out;
  })();

  const userPlaces = USER_PLACE_DEFS.map((p, i) => ({
    label: p.label,
    path: placePath(homeDir, p.sub),
    icon: USER_PLACE_ICONS[i],
  }));

  const systemPlaces = SYSTEM_PLACE_DEFS.map((p) => ({ label: p.label, path: p.path }));

  // ---- Keyboard navigation model -------------------------------------------
  // One flat list of every sidebar target (Places + System + Partitions) so
  // Up/Down walks across group boundaries, plus the display-order flattening of
  // the tree (top-level + expanded children) for the central pane.
  const placesCount = userPlaces.length;
  const deviceOffset = placesCount + systemPlaces.length;
  const sidebarItems: Array<{ kind: 'place'; path: string } | { kind: 'dev'; dev: StorageDevice }> = [
    ...userPlaces.map((p) => ({ kind: 'place' as const, path: p.path })),
    ...systemPlaces.map((p) => ({ kind: 'place' as const, path: p.path })),
    ...visibleDevices.map((d) => ({ kind: 'dev' as const, dev: d })),
  ];

  const flattenRows = (): Array<{ entry: DirEntry; depth: number }> => {
    const out: Array<{ entry: DirEntry; depth: number }> = [];
    const walk = (list: DirEntry[], depth: number) => {
      for (const e of list) {
        out.push({ entry: e, depth });
        if (e.isDir && expanded[e.path]) {
          const kids = (expanded[e.path] || []).filter((c) =>
            entryMatchesFilter(c, filterKind, '', showHidden),
          );
          walk(kids, depth + 1);
        }
      }
    };
    walk(filteredTop, 0);
    return out;
  };

  const activateSidebarItem = (it: (typeof sidebarItems)[number]) => {
    if (it.kind === 'place') {
      setSelectedEntry(null);
      void loadDirectory(it.path);
    } else {
      void handlePartitionClick(it.dev);
    }
  };

  const moveListSelection = (dir: number) => {
    const flat = flattenRows();
    if (flat.length === 0) return;
    let idx = flat.findIndex((r) => r.entry.path === selectedEntry?.path);
    if (idx === -1) idx = dir > 0 ? 0 : flat.length - 1;
    else idx = Math.max(0, Math.min(flat.length - 1, idx + dir));
    setSelectedEntry(flat[idx].entry);
  };

  // Focus the filter field and park the caret at its end. Used when a
  // text-editing key is pressed while the list/sidebar owns focus: it hands the
  // field back to the user, and because the field now owns focus every *later*
  // keystroke is handled natively by the browser, so callers only need to seed
  // the first one.
  const focusFilterAtEnd = (): HTMLInputElement | null => {
    const input = filterInputRef.current;
    if (!input) return null;
    input.focus();
    const len = input.value.length;
    input.setSelectionRange(len, len);
    return input;
  };

  // Shared by the sidebar and list containers. Left/Right hop regions,
  // Up/Down move the cursor, Enter acts (load place / expand folder / open file).
  const handleNav = (e: React.KeyboardEvent) => {
    // Type-to-filter: while navigating (list/sidebar owns focus), a printable
    // keystroke jumps to the filter field and seeds it, so users never need to
    // click it first. Control keys (arrows/Enter/Backspace/Tab/Escape, length>1)
    // fall through to the nav handling below. Path editing stays gated behind
    // the explicit 'Type path' button and is unaffected here.
    if (e.key.length === 1 && !e.ctrlKey && !e.metaKey && !e.altKey) {
      e.preventDefault();
      filterInputRef.current?.focus();
      setFilterText((prev) => prev + e.key);
      return;
    }
    // Text-editing intent while navigating: a user who typed a partial filter,
    // arrowed into the list to eyeball a result but didn't select it, then reaches
    // for Backspace / Ctrl+A / word-cursor keys means to keep editing the filter.
    // Jump focus back to the field and apply that first keystroke there. Plain
    // printable keys (incl. space) are handled by type-to-filter above; plain
    // Up/Down/Left/Right stay navigation keys — only the Ctrl/Cmd variants hop.
    const mod = e.ctrlKey || e.metaKey;
    // Delete on a highlighted list entry deletes it (same rm -rf flow as the
    // Sidebar tree), gated by the confirm dialog. Backspace and Delete with no
    // list selection keep the text-editing intent and hop to the filter field.
    if (e.key === 'Delete' && navFocus === 'list' && selectedEntry) {
      e.preventDefault();
      e.stopPropagation();
      setPendingDelete(selectedEntry);
      return;
    }
    if (e.key === 'Backspace' || e.key === 'Delete') {
      e.preventDefault();
      const input = focusFilterAtEnd();
      if (input && e.key === 'Backspace') setFilterText((v) => v.slice(0, -1));
      return;
    }
    if (mod && !e.altKey && e.key.toLowerCase() === 'a') {
      e.preventDefault();
      focusFilterAtEnd()?.select();
      return;
    }
    if (mod && !e.altKey && (e.key === 'ArrowLeft' || e.key === 'ArrowRight')) {
      e.preventDefault();
      const input = focusFilterAtEnd();
      if (input) {
        const dir = e.key === 'ArrowLeft' ? -1 : 1;
        const end = input.value.length;
        const np = wordBoundary(input.value, end, dir);
        if (e.shiftKey) input.setSelectionRange(Math.min(np, end), end);
        else input.setSelectionRange(np, np);
      }
      return;
    }
    if (mod && !e.altKey && (e.key === 'Home' || e.key === 'End')) {
      e.preventDefault();
      const input = focusFilterAtEnd();
      if (input) {
        const p = e.key === 'Home' ? 0 : input.value.length;
        if (e.shiftKey) {
          const anchor = input.selectionEnd ?? input.value.length;
          input.setSelectionRange(Math.min(p, anchor), Math.max(p, anchor));
        } else input.setSelectionRange(p, p);
      }
      return;
    }
    if (e.key === 'ArrowUp' || e.key === 'ArrowDown') {
      e.preventDefault();
      const dir = e.key === 'ArrowDown' ? 1 : -1;
      if (navFocus === 'sidebar') {
        setSidebarIdx((i) => Math.max(0, Math.min(sidebarItems.length - 1, i + dir)));
      } else {
        moveListSelection(dir);
      }
      return;
    }
    if (e.key === 'ArrowLeft') {
      e.preventDefault();
      if (navFocus === 'list') {
        setNavFocus('sidebar');
        placesRef.current?.focus();
      }
      return;
    }
    if (e.key === 'ArrowRight') {
      e.preventDefault();
      if (navFocus === 'sidebar') {
        setNavFocus('list');
        listRef.current?.focus();
        if (!selectedEntry) moveListSelection(1);
      }
      return;
    }
    if (e.key === 'Enter') {
      e.preventDefault();
      if (navFocus === 'sidebar') {
        const it = sidebarItems[sidebarIdx];
        if (it) activateSidebarItem(it);
        return;
      }
      const entry = selectedEntry;
      if (!entry) {
        moveListSelection(1);
        return;
      }
      if (entry.isDir) {
        // Enter descends into the folder in every mode, same as double-click. In
        // Select-Folder mode it must NOT confirm: the returned path is the
        // copy/move destination, so firing on a folder the user only meant to
        // open would silently target its parent. Choosing the highlighted folder
        // is the explicit Select button (which falls back to the current folder).
        setSelectedEntry(null);
        setFilterText('');
        void loadDirectory(entry.path);
      } else if (!isDirMode) {
        // selectedEntry already === entry (the keyboard cursor), so act on it
        // directly instead of via confirm() which reads the pre-update closure.
        if (isSave) setFileName(entry.name);
        else close(entry.path);
      }
      return;
    }
  };

  const renderTreeRows = (list: DirEntry[], depth: number): React.ReactNode => {
    return list.map((entry) => {
      // Keyboard-cursor highlight shows only while the list owns nav focus: hop
      // to the sidebar (Left) and the central selection highlight hides, matching
      // the sidebar's own kb-focus gating. Preview + Open still track selectedEntry.
      const isSelected = navFocus === 'list' && selectedEntry?.path === entry.path;
      const disabled = isDirMode && !entry.isDir;
      const isExpanded = Boolean(expanded[entry.path]);
      const isBusy = Boolean(loadingFolders[entry.path]);
      const children = (expanded[entry.path] || []).filter((c) =>
        entryMatchesFilter(c, filterKind, '', showHidden),
      );
      return (
        <React.Fragment key={entry.path}>
          <div
            className={`ws-fd-row ${isSelected ? 'selected' : ''} ${disabled ? 'dimmed' : ''}`}
            style={{ paddingLeft: `${8 + depth * 16}px` }}
            data-path={entry.path}
            onClick={() => {
              if (disabled) return;
              setNavFocus('list');
              listRef.current?.focus();
              handleEntryClick(entry);
            }}
            onDoubleClick={() => !disabled && handleEntryDoubleClick(entry)}
          >
            {entry.isDir ? (
              <button
                type="button"
                tabIndex={-1}
                className="ws-fd-chevron"
                onClick={(e) => {
                  e.stopPropagation();
                  setSelectedEntry(entry);
                  void toggleExpand(entry);
                  // Keep the keyboard cursor on the list container so Enter
                  // doesn't double-toggle via the focused chevron button.
                  setNavFocus('list');
                  listRef.current?.focus();
                }}
                title={isExpanded ? 'Collapse' : 'Expand'}
              >
                {isBusy ? (
                  <Loader2 size={11} className="spin" />
                ) : isExpanded ? (
                  <ChevronDown size={12} />
                ) : (
                  <ChevronRight size={12} />
                )}
              </button>
            ) : (
              <span className="ws-fd-chevron-spacer" />
            )}
            <EntryIcon entry={entry} />
            <span className="ws-fd-row-name">{entry.name}</span>
            {!entry.isDir && (
              <span className="ws-fd-row-size">{formatSize(entry.size)}</span>
            )}
          </div>
          {entry.isDir && isExpanded && children.length > 0 && renderTreeRows(children, depth + 1)}
        </React.Fragment>
      );
    });
  };

  const selectedExt = selectedEntry ? extOf(selectedEntry.name) : '';
  const isSelectedImg = Boolean(selectedEntry && !selectedEntry.isDir && IMAGE_EXTS.has(selectedExt));
  const isSelectedVid = Boolean(selectedEntry && !selectedEntry.isDir && VIDEO_EXTS.has(selectedExt));
  const isSelectedAud = Boolean(selectedEntry && !selectedEntry.isDir && AUDIO_EXTS.has(selectedExt));
  const isSelectedOffice = Boolean(selectedEntry && !selectedEntry.isDir && officePreviewKind(selectedExt));

  return createPortal(
    <div className="agent-dialog-overlay" onPointerDown={() => close(null)}>
      <div
        className="agent-dialog ws-fd-dialog animate-fade-in"
        onPointerDown={(e) => e.stopPropagation()}
        onKeyDown={(e) => {
          if (e.key === 'Escape') {
            e.preventDefault();
            close(null);
          } else if ((e.ctrlKey || e.metaKey) && !e.altKey && e.key.toLowerCase() === 'h') {
            e.preventDefault();
            e.stopPropagation();
            toggleHidden();
          }
        }}
      >
        {/* Top portal-style header */}
        <div className="ws-fd-header">
          <button type="button" className="ws-fd-cancel-btn" onClick={() => close(null)}>
            Cancel
          </button>
          <span className="ws-fd-title">{title}</span>
          <div className="ws-fd-header-actions">
            <button
              type="button"
              className={`ws-file-icon-btn ${showHidden ? 'active' : ''}`}
              title={showHidden ? 'Hide dotfiles (Ctrl+H)' : 'Show dotfiles (Ctrl+H)'}
              onClick={toggleHidden}
            >
              {showHidden ? <Eye size={14} /> : <EyeOff size={14} />}
            </button>
            <button
              type="button"
              className="ws-file-confirm-btn"
              disabled={!canConfirm}
              onClick={confirm}
            >
              <Check size={13} />
              <span>{isSave ? 'Save' : isDirMode ? 'Select' : 'Open'}</span>
            </button>
          </div>
        </div>

        {/* Save As filename bar */}
        {isSave && (
          <div className="ws-fd-save-bar">
            <span className="ws-file-save-label">Name:</span>
            <input
              ref={nameInputRef}
              className="ws-file-path-input"
              value={fileName}
              spellCheck={false}
              autoFocus
              placeholder="filename.ext"
              onChange={(e) => setFileName(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter') {
                  e.preventDefault();
                  confirm();
                }
              }}
            />
          </div>
        )}

        {/* Navigation / breadcrumb / search bar */}
        <div className="ws-fd-nav-bar">
          <button
            type="button"
            className="ws-file-icon-btn"
            disabled={navHistory.length === 0}
            title="Back"
            onClick={() => {
              const prev = navHistory[navHistory.length - 1];
              if (!prev) return;
              setNavHistory((h) => h.slice(0, -1));
              setSelectedEntry(null);
              void loadDirectory(prev, false);
              // Keep keyboard nav alive after a path change: focus the filter so
              // the first ArrowDown starts walking the central list.
              filterInputRef.current?.focus();
            }}
          >
            <ArrowLeft size={13} />
          </button>
          <button
            type="button"
            className="ws-file-icon-btn"
            disabled={currentDir === '/'}
            title="Parent folder"
            onClick={() => {
              setSelectedEntry(null);
              void loadDirectory(parentOf(currentDir));
              filterInputRef.current?.focus();
            }}
          >
            <ArrowUp size={13} />
          </button>

          {editingPath ? (
            <input
              ref={pathEditRef}
              className="ws-file-path-input"
              value={pathInput}
              spellCheck={false}
              onChange={(e) => setPathInput(e.target.value)}
              onBlur={() => setEditingPath(false)}
              onKeyDown={(e) => {
                if (e.key === 'Enter') {
                  e.preventDefault();
                  setEditingPath(false);
                  setSelectedEntry(null);
                  void loadDirectory(pathInput);
                  filterInputRef.current?.focus();
                } else if (e.key === 'Escape') {
                  e.stopPropagation();
                  setPathInput(currentDir);
                  setEditingPath(false);
                }
              }}
            />
          ) : (
            <div
              ref={breadcrumbsRef}
              className="ws-fd-breadcrumbs"
              onWheel={(e) => {
                if (e.deltaY !== 0) {
                  e.currentTarget.scrollLeft += e.deltaY;
                }
              }}
              onDoubleClick={() => {
                setEditingPath(true);
                setTimeout(() => pathEditRef.current?.select(), 20);
              }}
            >
              {breadcrumbs.map((b, i) => (
                <React.Fragment key={b.path}>
                  {i > 0 && <span className="ws-fd-bc-sep">/</span>}
                  <button
                    type="button"
                    className={`ws-fd-bc-btn ${i === breadcrumbs.length - 1 ? 'current' : ''}`}
                    onClick={() => {
                      setSelectedEntry(null);
                      void loadDirectory(b.path);
                      // Keep keyboard nav alive after jumping to a path segment:
                      // focus the filter so the first ArrowDown starts walking
                      // the central list, exactly like when it holds focus on open.
                      filterInputRef.current?.focus();
                    }}
                  >
                    {b.label === '/' ? '/' : b.label}
                  </button>
                </React.Fragment>
              ))}
            </div>
          )}

          <button
            type="button"
            className="ws-file-icon-btn"
            title="Type path"
            onClick={() => {
              setEditingPath(true);
              setTimeout(() => {
                pathEditRef.current?.focus();
                pathEditRef.current?.select();
              }, 20);
            }}
          >
            <Edit3 size={12} />
          </button>

          <input
            ref={filterInputRef}
            className="ws-fd-search-input"
            value={filterText}
            placeholder="Filter..."
            spellCheck={false}
            autoFocus={!isSave && !opts.directory}
            onChange={(e) => setFilterText(e.target.value)}
            onKeyDown={(e) => {
              // Hand focus from the filter field into the file list on ArrowDown,
              // mirroring the Sidebar search -> results jump.
              if (e.key === 'ArrowDown') {
                e.preventDefault();
                setNavFocus('list');
                listRef.current?.focus();
                if (!selectedEntry) moveListSelection(1);
              }
            }}
          />
        </div>

        {/* 3-pane body: Places/Partitions | Expandable Tree | Preview */}
        <div className="ws-fd-body">
          {/* Left sidebar: Places + System + Mounted Partitions */}
          <aside
            className="ws-fd-places"
            ref={placesRef}
            tabIndex={0}
            onFocus={() => setNavFocus('sidebar')}
            onKeyDown={handleNav}
          >
            <div className="ws-fd-places-group">
              <div className="ws-fd-places-label">Places</div>
              {userPlaces.map((p, i) => {
                const kb = navFocus === 'sidebar' && sidebarIdx === i;
                return (
                  <button
                    key={p.path}
                    type="button"
                    tabIndex={-1}
                    data-kb={kb ? '1' : undefined}
                    className={`ws-fd-place-btn ${currentDir === p.path ? 'active' : ''} ${kb ? 'kb-focus' : ''}`}
                    onPointerDown={(e) => {
                      if (e.button !== 0) return;
                      setNavFocus('sidebar');
                      setSidebarIdx(i);
                      setSelectedEntry(null);
                      void loadDirectory(p.path);
                      placesRef.current?.focus();
                    }}
                  >
                    {p.icon}
                    <span>{p.label}</span>
                  </button>
                );
              })}
            </div>

            <div className="ws-fd-places-group">
              <div className="ws-fd-places-label">System</div>
              {systemPlaces.map((p, i) => {
                const gi = placesCount + i;
                const kb = navFocus === 'sidebar' && sidebarIdx === gi;
                return (
                  <button
                    key={p.path}
                    type="button"
                    tabIndex={-1}
                    data-kb={kb ? '1' : undefined}
                    className={`ws-fd-place-btn ${currentDir === p.path ? 'active' : ''} ${kb ? 'kb-focus' : ''}`}
                    onPointerDown={(e) => {
                      if (e.button !== 0) return;
                      setNavFocus('sidebar');
                      setSidebarIdx(gi);
                      setSelectedEntry(null);
                      void loadDirectory(p.path);
                      placesRef.current?.focus();
                    }}
                  >
                    <FolderRoot size={13} />
                    <span>{p.label}</span>
                  </button>
                );
              })}
            </div>

            {visibleDevices.length > 0 && (
              <div className="ws-fd-places-group">
                <div className="ws-fd-places-label">Partitions</div>
                {visibleDevices.map((dev, i) => {
                  const mp = dev.mountpoint || '';
                  const active = Boolean(mp && (currentDir === mp || currentDir.startsWith(mp + '/')));
                  const gi = deviceOffset + i;
                  const kb = navFocus === 'sidebar' && sidebarIdx === gi;
                  return (
                    <button
                      key={dev.name}
                      type="button"
                      tabIndex={-1}
                      data-kb={kb ? '1' : undefined}
                      className={`ws-fd-place-btn ${active ? 'active' : ''} ${kb ? 'kb-focus' : ''}`}
                      title={`${dev.label || dev.name} (${dev.size})${mp ? ` → ${mp}` : ' (click to mount)'}`}
                      onPointerDown={(e) => {
                        if (e.button !== 0) return;
                        setNavFocus('sidebar');
                        setSidebarIdx(gi);
                        void handlePartitionClick(dev);
                        placesRef.current?.focus();
                      }}
                    >
                      <HardDrive size={13} />
                      <span className="ws-fd-place-text">{dev.label || dev.name}</span>
                      <span className="ws-fd-place-size">{dev.size}</span>
                    </button>
                  );
                })}
              </div>
            )}
          </aside>

          {/* Center directory listing with expandable folders */}
          <div
            className="ws-fd-list"
            ref={listRef}
            tabIndex={0}
            onFocus={() => setNavFocus('list')}
            onKeyDown={handleNav}
          >
            {loading ? (
              <div className="ws-file-empty">
                <Loader2 size={16} className="spin" />
                <span>Loading…</span>
              </div>
            ) : error ? (
              <div className="ws-file-empty ws-file-error">{error}</div>
            ) : filteredTop.length === 0 ? (
              <div className="ws-file-empty">Empty or no matching items</div>
            ) : (
              renderTreeRows(filteredTop, 0)
            )}
          </div>

          {/* Right preview pane */}
          <aside className="ws-fd-preview">
            {!selectedEntry ? (
              <div className="ws-fd-preview-empty">
                <FolderOpen size={24} color="var(--text-muted)" />
                <span>Select a file or folder to preview</span>
              </div>
            ) : selectedEntry.isDir ? (
              <div className="ws-fd-preview-meta">
                <Folder size={34} color="var(--accent-yellow)" />
                <div className="ws-fd-preview-name">{selectedEntry.name}</div>
                <div className="ws-fd-preview-sub">Folder</div>
                <div className="ws-fd-preview-path">{selectedEntry.path}</div>
              </div>
            ) : isSelectedImg ? (
              <div className="ws-fd-preview-media-wrap">
                <img
                  src={getMediaUrl(selectedEntry.path)}
                  alt={selectedEntry.name}
                  className="ws-fd-preview-img"
                />
                <div className="ws-fd-preview-caption">
                  <span>{selectedEntry.name}</span>
                  <span>{formatSize(selectedEntry.size)}</span>
                </div>
              </div>
            ) : isSelectedVid ? (
              <div className="ws-fd-preview-media-wrap">
                <video
                  src={getMediaUrl(selectedEntry.path)}
                  controls
                  muted
                  className="ws-fd-preview-video"
                />
                <div className="ws-fd-preview-caption">
                  <span>{selectedEntry.name}</span>
                  <span>{formatSize(selectedEntry.size)}</span>
                </div>
              </div>
            ) : isSelectedAud ? (
              <div className="ws-fd-preview-meta">
                <Music size={30} color="var(--accent-green)" />
                <div className="ws-fd-preview-name">{selectedEntry.name}</div>
                <audio
                  src={getMediaUrl(selectedEntry.path)}
                  controls
                  style={{ width: '100%', marginTop: '8px' }}
                />
              </div>
            ) : isSelectedOffice ? (
              <div className="ws-fd-preview-text-wrap">
                <div className="ws-fd-preview-caption">
                  <span>{selectedEntry.name}</span>
                  <span>{formatSize(selectedEntry.size)}</span>
                </div>
                <React.Suspense fallback={null}>
                  <OfficeMiniPreview path={selectedEntry.path} ext={selectedExt} size={selectedEntry.size} />
                </React.Suspense>
              </div>
            ) : (
              <div className="ws-fd-preview-text-wrap">
                <div className="ws-fd-preview-caption">
                  <span>{selectedEntry.name}</span>
                  <span>{formatSize(selectedEntry.size)}</span>
                </div>
                {previewLoading ? (
                  <div className="ws-file-empty">
                    <Loader2 size={14} className="spin" />
                  </div>
                ) : previewError ? (
                  <div className="ws-fd-preview-empty">{previewError}</div>
                ) : (
                  <pre className="ws-fd-preview-pre">{previewText || '(empty file)'}</pre>
                )}
              </div>
            )}
          </aside>
        </div>

        {/* Footer: File type filter (custom upward Matugen popup) */}
        <div className="ws-fd-footer">
          <div className="ws-fd-footer-path">{selectedEntry?.path || currentDir}</div>
          <div className="ws-fd-filter-wrap" ref={filterMenuRef}>
            {filterMenuOpen && (
              <div className="ws-fd-filter-menu animate-fade-in">
                {(
                  [
                    { id: 'all', label: 'All Files' },
                    { id: 'code', label: 'Code & Config' },
                    { id: 'images', label: 'Images' },
                    { id: 'media', label: 'Audio & Video' },
                    { id: 'docs', label: 'Documents & Logs' },
                  ] as Array<{ id: FilterKind; label: string }>
                ).map((opt) => (
                  <button
                    key={opt.id}
                    type="button"
                    className={`ws-fd-filter-option ${filterKind === opt.id ? 'active' : ''}`}
                    onClick={() => {
                      setFilterKind(opt.id);
                      setFilterMenuOpen(false);
                    }}
                  >
                    <span>{opt.label}</span>
                  </button>
                ))}
              </div>
            )}
            <button
              type="button"
              className={`ws-fd-filter-btn ${filterMenuOpen ? 'open' : ''}`}
              onClick={() => setFilterMenuOpen((v) => !v)}
              aria-label="File type filter"
            >
              <span>
                {filterKind === 'all'
                  ? 'All Files'
                  : filterKind === 'code'
                    ? 'Code & Config'
                    : filterKind === 'images'
                      ? 'Images'
                      : filterKind === 'media'
                        ? 'Audio & Video'
                        : 'Documents & Logs'}
              </span>
              {filterMenuOpen ? <ChevronUp size={13} /> : <ChevronDown size={13} />}
            </button>
          </div>
        </div>
      </div>
      {pendingDelete && (
        <div
          className="agent-dialog-overlay"
          onPointerDown={(e) => { e.stopPropagation(); closeDeletePrompt(); }}
        >
          <div className="agent-dialog" onPointerDown={(e) => e.stopPropagation()}>
            <div className="agent-dialog-title">Delete {pendingDelete.isDir ? 'folder' : 'file'}?</div>
            <div className="agent-dialog-body">
              <span className="agent-dialog-name">{pendingDelete.name}</span>
              <span className="agent-dialog-hint">{pendingDelete.isDir ? 'This recursively removes the folder and everything in it.' : "This removes it from disk. This can't be undone."}</span>
            </div>
            <div className="agent-dialog-actions">
              <button type="button" className="agent-dialog-btn" onClick={closeDeletePrompt}>Cancel</button>
              <button type="button" autoFocus className="agent-dialog-btn danger" onClick={() => { void confirmDelete(); closeDeletePrompt(); }}>Delete</button>
            </div>
          </div>
        </div>
      )}
    </div>,
    document.body,
  );
};
