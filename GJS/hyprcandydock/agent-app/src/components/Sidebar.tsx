import React, { useState, useEffect, useRef, useMemo, useCallback } from 'react';
import { createPortal } from 'react-dom';
import {
  Folder,
  FolderOpen,
  File,
  FileCode,
  FileText,
  FileJson,
  Image as ImageIcon,
  Video,
  Music,
  Home,
  ChevronLeft,
  ChevronRight,
  ChevronDown,
  ChevronUp,
  RefreshCw,
  Eye,
  EyeOff,
  Search,
  X,
  FolderSearch,
  Plus,
  Check,
  Copy,
  Clipboard,
  Trash2,
  Move,
  PenLine,
  HardDrive,
  Usb,
  LogOut,
  ListChecks,
  CheckSquare,
  Square,
} from 'lucide-react';
import { useStore, setStore, getStore, storeActions, FileSystemItem } from '../store';
import { bridge } from '../bridge';
import { fileStatusClass, fileStatusLetter, buildFolderStatus } from '../utils/gitStatus';
import { FileIcon } from '../utils/fileIcons';
import { RenameDialog } from './RenameDialog';
import { getMediaUrl } from '../utils/media';
import { officePreviewKind } from './office/officeTypes';

const OfficeMiniPreview = React.lazy(() => import('./office/OfficeMiniPreview').then(m => ({ default: m.OfficeMiniPreview })));
import { ConflictConfirmDialog } from './ConflictConfirmDialog';
import { detectCopyMoveConflicts, runCopyMove, type CopyMoveConflict, type OpEntry } from '../utils/fileOps';

// ── Storage device types ──────────────────────────────────────────────────────
interface StorageDevice {
  name: string;       // kernel name e.g. "sdb1"
  label: string;      // human label or fallback to name
  fstype: string;
  mountpoint: string | null;
  size: string;
  hotplug: boolean;   // true = external/USB
  path: string;       // /dev/xxx
}

// ── StorageStrip — mounted/attached drives row in the Files header ────────────
const StorageStrip: React.FC<{ onNavigate: (mp: string) => void }> = ({ onNavigate }) => {
  const [devices, setDevices] = useState<StorageDevice[]>([]);
  const [contextMenu, setContextMenu] = useState<{ device: StorageDevice; x: number; y: number } | null>(null);
  const [mounting, setMounting] = useState<string | null>(null);
  const stripRef = useRef<HTMLDivElement>(null);

  const fetchDevices = useCallback(async () => {
    try {
      const res = await bridge.runtimeRequest('/api/storage/list', {}, 'GET');
      setDevices((res?.devices || []) as StorageDevice[]);
    } catch { /* runtime offline */ }
  }, []);

  useEffect(() => {
    fetchDevices();
    // Poll every 4 s — cheap enough and catches auto-mount events
    const id = setInterval(fetchDevices, 4000);
    return () => clearInterval(id);
  }, [fetchDevices]);

  // Filter out system partitions and internal subvolumes like /var/tmp or /
  const visibleDevices = useMemo(() => {
    return devices.filter(dev => {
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

  // Enable smooth horizontal scrolling via vertical mouse wheel
  useEffect(() => {
    const el = stripRef.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      if (el.scrollWidth <= el.clientWidth) return;
      const delta = Math.abs(e.deltaY) > Math.abs(e.deltaX) ? e.deltaY : e.deltaX;
      if (!delta) return;
      e.preventDefault();
      el.scrollLeft += delta;
    };
    el.addEventListener('wheel', onWheel, { passive: false });
    return () => el.removeEventListener('wheel', onWheel);
  }, [visibleDevices]);

  // Close context menu on outside press, blur, or Escape (matching tab-context-menu)
  useEffect(() => {
    if (!contextMenu) return;
    const close = () => setContextMenu(null);
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') close(); };
    window.addEventListener('pointerdown', close);
    window.addEventListener('blur', close);
    window.addEventListener('keydown', onKey);
    return () => {
      window.removeEventListener('pointerdown', close);
      window.removeEventListener('blur', close);
      window.removeEventListener('keydown', onKey);
    };
  }, [contextMenu]);

  const handleClick = async (dev: StorageDevice) => {
    if (dev.mountpoint) {
      onNavigate(dev.mountpoint);
      return;
    }
    if (!dev.hotplug) return; // internal unmounted — user mounts via gnome-disks
    setMounting(dev.name);
    try {
      const res = await bridge.runtimeRequest('/api/storage/mount', { device: dev.name });
      if (res?.mountpoint) {
        onNavigate(res.mountpoint);
        await fetchDevices();
      }
    } catch (e: any) {
      console.warn('[StorageStrip] Mount failed:', e?.message);
    } finally {
      setMounting(null);
    }
  };

  const handleUnmount = async (dev: StorageDevice) => {
    setContextMenu(null);
    const unmountingMountpoint = dev.mountpoint;
    try {
      await bridge.runtimeRequest('/api/storage/unmount', { device: dev.name });
      await fetchDevices();
      const cur = getStore().currentPath;
      if (unmountingMountpoint && (cur === unmountingMountpoint || cur.startsWith(unmountingMountpoint + '/'))) {
        await storeActions.refreshDirectory();
      }
    } catch (e: any) {
      console.warn('[StorageStrip] Unmount failed:', e?.message);
    }
  };

  if (visibleDevices.length === 0) return null;

  return (
    <div className="storage-strip" ref={stripRef}>
      {visibleDevices.map(dev => {
        const isMounted  = !!dev.mountpoint;
        const isExternal = dev.hotplug;
        const isBusy     = mounting === dev.name;
        const Icon       = isExternal ? Usb : HardDrive;
        const label      = dev.label || dev.name;
        const tip        = `${label} (${dev.size})${isMounted ? ` → ${dev.mountpoint}` : ' — click to mount'}`;

        return (
          <button
            key={dev.name}
            type="button"
            className={`storage-chip ${isMounted ? 'mounted' : 'unmounted'} ${isExternal ? 'external' : 'internal'}`}
            title={tip}
            disabled={isBusy || (!isMounted && !isExternal)}
            onClick={() => handleClick(dev)}
            onContextMenu={e => {
              e.preventDefault();
              e.stopPropagation();
              if (isMounted && isExternal) {
                setContextMenu({ device: dev, x: e.clientX, y: e.clientY });
              }
            }}
          >
            {isBusy
              ? <RefreshCw size={11} className="spin" />
              : <Icon size={11} />
            }
            <span className="storage-chip-label">{label}</span>
            {!isMounted && <span className="storage-chip-dot unmounted-dot" />}
          </button>
        );
      })}

      {contextMenu && createPortal(
        <div
          className="agent-context-menu tab-context-menu"
          style={{
            position: 'fixed',
            left: Math.min(contextMenu.x, window.innerWidth - 220),
            top: Math.min(contextMenu.y, window.innerHeight - 80),
            zIndex: 9999,
          }}
          onPointerDown={e => e.stopPropagation()}
          onContextMenu={e => e.preventDefault()}
        >
          <button
            type="button"
            className="danger"
            onClick={() => handleUnmount(contextMenu.device)}
          >
            <LogOut size={13} />
            <span>Unmount "{contextMenu.device.label || contextMenu.device.name}"</span>
          </button>
        </div>,
        document.body
      )}
    </div>
  );
};

function getFileIcon(name: string, isDir: boolean) {
  // Centralized VSCode-style per-format glyphs (see utils/fileIcons); colors
  // stay on the live theme palette so they re-tint with the wallpaper.
  return <FileIcon name={name} isDir={isDir} size={13} />;
}

function formatSize(bytes?: number): string {
  if (bytes === undefined || bytes === null || bytes === 0) return '';
  if (bytes < 1024) return bytes + 'B';
  if (bytes < 1024 * 1024) return (bytes / 1024).toFixed(0) + 'K';
  return (bytes / (1024 * 1024)).toFixed(1) + 'M';
}

type ProjectEntry = { name: string; isDir: boolean; size: number; path: string; relPath?: string };

// Extension buckets for the sidebar preview pane (mirrors WorkspaceFileDialog).
const PREVIEW_IMAGE_EXTS = new Set(['png', 'jpg', 'jpeg', 'gif', 'webp', 'svg', 'bmp', 'ico']);
const PREVIEW_VIDEO_EXTS = new Set(['mp4', 'webm', 'mkv', 'mov', 'avi', 'm4v']);
const PREVIEW_AUDIO_EXTS = new Set(['mp3', 'wav', 'ogg', 'flac', 'm4a', 'aac', 'opus']);

function extOfPreview(name: string): string {
  const i = name.lastIndexOf('.');
  return i > 0 ? name.slice(i + 1).toLowerCase() : '';
}

export const Sidebar: React.FC = () => {
  const [store] = useStore();
  // One representative status per folder (highest-ranked descendant), used for
  // the aggregate dot on the right of each directory row.
  const folderStatus = useMemo(
    () => buildFolderStatus(store.projectPath, store.gitStatus, store.errorFiles),
    [store.projectPath, store.gitStatus, store.errorFiles],
  );
  const [filterSearch, setFilterSearch] = useState('');
  const [projectSearch, setProjectSearch] = useState('');
  const [projectFiles, setProjectFiles] = useState<ProjectEntry[]>([]);
  const [expandedFolders, setExpandedFolders] = useState<Set<string>>(new Set());
  const [folderChildren, setFolderChildren] = useState<Record<string, ProjectEntry[]>>({});
  const [loadingFolders, setLoadingFolders] = useState<Set<string>>(new Set());
  const [loadingProject, setLoadingProject] = useState(false);
  const [contextMenu, setContextMenu] = useState<{ x: number; y: number; entry: ProjectEntry } | null>(null);
  // In-app themed delete confirmation (QtWebEngine can't reliably show window.confirm).
  // Holds one entry for a single delete, or the whole checked set for a bulk delete.
  const [pendingDelete, setPendingDelete] = useState<OpEntry[] | null>(null);
  // In-app rename prompt (shared RenameDialog) for a tree entry.
  const [pendingRename, setPendingRename] = useState<ProjectEntry | null>(null);
  // Nautilus-style recursive search matches, surfaced as a flat top section.
  const [fileResults, setFileResults] = useState<ProjectEntry[] | null>(null);
  const [projectResults, setProjectResults] = useState<ProjectEntry[] | null>(null);
  // Folder the project tree should scroll to + flash after a search "jump to".
  const [revealPath, setRevealPath] = useState<string | null>(null);
  const [selectedPath, setSelectedPath] = useState<string | null>(null);
  // Multi-select: entered from the context menu's "Select" item. While on, rows
  // show a checkbox and clicking toggles membership instead of opening; a further
  // right-click runs Copy/Move/Delete across every checked entry.
  const [selectMode, setSelectMode] = useState(false);
  const [selected, setSelected] = useState<Map<string, OpEntry>>(new Map());
  // A pending copy/move that hit name collisions at the destination, awaiting the
  // merge/replace confirmation. Null when nothing is queued.
  const [pendingConflict, setPendingConflict] = useState<
    { action: 'copy' | 'move'; entries: OpEntry[]; dest: string; conflicts: CopyMoveConflict[] } | null
  >(null);

  // Close context menu on outside press, blur, or Escape (matching StorageStrip & tab-context-menu)
  useEffect(() => {
    if (!contextMenu) return;
    const close = () => setContextMenu(null);
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') close(); };
    window.addEventListener('pointerdown', close);
    window.addEventListener('blur', close);
    window.addEventListener('keydown', onKey);
    return () => {
      window.removeEventListener('pointerdown', close);
      window.removeEventListener('blur', close);
      window.removeEventListener('keydown', onKey);
    };
  }, [contextMenu]);

  // Escape cancels, Enter accepts the delete prompt. The dialog is portalled into
  // document.body, so it is not an ancestor of the focused search input and the
  // panel's own onKeyDown never sees either key -- listen on the window in the
  // capture phase and stop them there, then hand focus back to the sidebar.
  useEffect(() => {
    if (!pendingDelete) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        setPendingDelete(null);
        storeActions.focusSidebar();
      } else if (e.key === 'Enter') {
        e.preventDefault();
        e.stopPropagation();
        void confirmDelete();
        storeActions.focusSidebar();
      }
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pendingDelete]);

  const sidebarPanelRef = useRef<HTMLDivElement>(null);
  const projectTreeRef = useRef<HTMLDivElement>(null);
  const fileSearchInputRef = useRef<HTMLInputElement>(null);
  const projectSearchInputRef = useRef<HTMLInputElement>(null);
  // Last-seen mtime per watched directory, for the explorer auto-refresh poll.
  const dirMtimeRef = useRef<Record<string, number>>({});
  // Breadcrumb row slides horizontally on vertical wheel (it overflows, not scrolls).
  const breadcrumbsRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const el = breadcrumbsRef.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      if (el.scrollWidth <= el.clientWidth) return;
      const delta = e.deltaY || e.deltaX;
      if (!delta) return;
      e.preventDefault();
      el.scrollLeft += delta;
    };
    el.addEventListener('wheel', onWheel, { passive: false });
    return () => el.removeEventListener('wheel', onWheel);
  }, [store.sidebarMode, store.currentPath]);

  // Resize handling
  const isResizing = useRef(false);
  const startX = useRef(0);
  const startWidth = useRef(0);

  const startResize = (e: React.MouseEvent) => {
    e.preventDefault();
    isResizing.current = true;
    startX.current = e.clientX;
    startWidth.current = store.sidebarWidth;

    const onMouseMove = (moveEvent: MouseEvent) => {
      if (!isResizing.current) return;
      const delta = moveEvent.clientX - startX.current;
      const newWidth = Math.max(180, Math.min(window.innerWidth * 0.6, startWidth.current + delta));
      storeActions.setSidebarWidth(newWidth);
    };

    const onMouseUp = () => {
      isResizing.current = false;
      window.removeEventListener('mousemove', onMouseMove);
      window.removeEventListener('mouseup', onMouseUp);
    };

    window.addEventListener('mousemove', onMouseMove);
    window.addEventListener('mouseup', onMouseUp);
  };

  // Initial load of filesystem directory
  useEffect(() => {
    storeActions.refreshDirectory();
  }, [store.currentPath]);

  // When superuser authentication succeeds for a protected folder, refresh the active path
  useEffect(() => {
    const onUnlocked = (e: any) => {
      const path = e.detail?.path;
      if (store.currentPath === path) {
        void storeActions.refreshDirectory();
      } else if (path && folderChildren[path]) {
        void listFolder(path).then(entries => {
          if (entries.length > 0) applyFolderEntries(path, entries);
        });
      }
    };
    window.addEventListener('agent_sudo_unlocked', onUnlocked);
    return () => window.removeEventListener('agent_sudo_unlocked', onUnlocked);
  }, [store.currentPath, folderChildren]);

  // List a folder into sorted tree entries (dirs first, case-insensitive name).
  const listFolder = async (folderPath: string): Promise<ProjectEntry[]> => {
    try {
      const items = await bridge.listDirectory(folderPath);
      return items
        .map(i => ({ name: i.name, isDir: i.isDir, size: i.size, path: `${folderPath.replace(/\/$/, '')}/${i.name}` }))
        .sort((a, b) => Number(b.isDir) - Number(a.isDir) || a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' }));
    } catch (e: any) {
      const msg = String(e?.message || e || '');
      if (msg.includes('PERMISSION_DENIED') || msg.includes('Permission denied') || msg.includes('EACCES')) {
        storeActions.openPasswordPrompt(folderPath, undefined, 'directory', 'sidebar');
      }
      return [];
    }
  };

  // Push freshly-listed entries into the right bucket: project root goes to
  // projectFiles, any nested folder updates its cached children.
  const applyFolderEntries = (folderPath: string, entries: ProjectEntry[]) => {
    const root = store.projectPath.replace(/\/$/, '');
    if (store.sidebarMode === 'project' && folderPath.replace(/\/$/, '') === root) {
      setProjectFiles(entries);
      setStore({ projectFiles: entries });
    } else {
      setFolderChildren(prev => ({ ...prev, [folderPath]: entries }));
    }
  };

  // Load project root
  const loadProjectDir = async (dirPath: string) => {
    setLoadingProject(true);
    try {
      const sorted = await listFolder(dirPath);
      setProjectFiles(sorted);
      setStore({ projectFiles: sorted, projectPath: dirPath });
      storeActions.refreshGitStatus();
      setFolderChildren({});
      setExpandedFolders(new Set());
    } catch (e) {
      console.warn('Error loading project directory:', e);
    } finally {
      setLoadingProject(false);
    }
  };

  useEffect(() => {
    if (store.projectPath) {
      loadProjectDir(store.projectPath);
    }
  }, [store.projectPath]);

  const shellQuote = (value: string) => `'${value.replace(/'/g, `'\\''`)}'`;
  const parentDirOf = (p: string) => p.slice(0, p.lastIndexOf('/')) || '/';
  const navFolder = () => (store.sidebarMode === 'project' ? store.projectPath : store.currentPath);

  // After a copy/move/delete, refresh just the affected folder(s) in place so
  // the tree doesn't reset expansion, and nudge git status in project mode.
  const refreshAfterMutation = async (srcPath: string, destDir?: string) => {
    if (store.sidebarMode === 'project') {
      const parent = parentDirOf(srcPath);
      try { applyFolderEntries(parent, await listFolder(parent)); } catch { /* folder vanished */ }
      if (destDir && destDir.replace(/\/$/, '') !== parent.replace(/\/$/, '')) {
        try { applyFolderEntries(destDir, await listFolder(destDir)); } catch { /* dest not tracked */ }
      }
      storeActions.refreshGitStatus();
    } else {
      await storeActions.refreshDirectory();
    }
  };

  // Toggle one row's membership in the multi-selection.
  const toggleSelected = (entry: ProjectEntry) => {
    setSelected((prev) => {
      const next = new Map(prev);
      if (next.has(entry.path)) next.delete(entry.path);
      else next.set(entry.path, { path: entry.path, isDir: entry.isDir, name: entry.name });
      return next;
    });
  };
  // "Select" from the menu: enter select mode with this row already checked.
  const beginSelect = (entry: ProjectEntry) => {
    setSelectMode(true);
    setSelected(new Map([[entry.path, { path: entry.path, isDir: entry.isDir, name: entry.name }]]));
  };
  const clearSelection = () => { setSelectMode(false); setSelected(new Map()); };

  // Entries an action applies to: the checked set while multi-selecting (the
  // right-clicked row joins it if not already checked), else just that row.
  const actionTargets = (entry: ProjectEntry): OpEntry[] => {
    if (selectMode && selected.size) {
      if (!selected.has(entry.path)) {
        const next = new Map(selected);
        next.set(entry.path, { path: entry.path, isDir: entry.isDir, name: entry.name });
        setSelected(next);
        return [...next.values()];
      }
      return [...selected.values()];
    }
    return [{ path: entry.path, isDir: entry.isDir, name: entry.name }];
  };

  const runFileAction = async (action: 'copy' | 'move' | 'delete' | 'rename' | 'copy-path') => {
    const entry = contextMenu?.entry;
    setContextMenu(null);
    if (!entry) return;
    if (action === 'copy-path') { void bridge.copyToClipboard(entry.path); return; }
    if (action === 'rename') { setPendingRename(entry); return; }
    if (action === 'delete') { setPendingDelete(actionTargets(entry)); return; }
    if (action === 'copy' || action === 'move') {
      const targets = actionTargets(entry);
      const destination = await bridge.openFileDialog({ directory: true, currentFolder: navFolder(), origin: 'sidebar' });
      if (!destination) return;
      const conflicts = await detectCopyMoveConflicts(targets, destination);
      if (conflicts.length) { setPendingConflict({ action, entries: targets, dest: destination, conflicts }); return; }
      await runCopyMove(action, targets, destination);
      await refreshAfterMutation(targets[0].path, destination);
      clearSelection();
    }
  };

  // Runs the queued copy/move once the user confirms merging/replacing collisions.
  const commitConflict = async () => {
    const p = pendingConflict;
    setPendingConflict(null);
    if (!p) return;
    await runCopyMove(p.action, p.entries, p.dest);
    await refreshAfterMutation(p.entries[0].path, p.dest);
    clearSelection();
  };

  const confirmDelete = async () => {
    const list = pendingDelete;
    setPendingDelete(null);
    if (!list || !list.length) return;
    for (const en of list) await bridge.execCommand(`rm -rf -- ${shellQuote(en.path)}`, navFolder() || undefined);
    for (const en of list) await refreshAfterMutation(en.path);
    clearSelection();
  };

  // Rename keeps the entry in place: swap only the leaf name under its current
  // parent, then refresh that parent folder (renamePath re-points any open tabs).
  const confirmRename = async (newName: string) => {
    const entry = pendingRename;
    setPendingRename(null);
    if (!entry) return;
    const parent = parentDirOf(entry.path);
    const newPath = `${parent === '/' ? '' : parent}/${newName}`;
    if (newPath === entry.path) return;
    await storeActions.renamePath(entry.path, newPath);
    await refreshAfterMutation(entry.path);
  };

  // Nautilus-style recursive search: debounce a query, fetch flat matches, and
  // render them as a top section (so a deep file shows even if its collapsed
  // ancestors aren't in the loaded tree).
  useEffect(() => {
    if (store.sidebarMode !== 'files') { setFileResults(null); return; }
    const q = filterSearch.trim();
    if (!q || !store.currentPath) { setFileResults(null); return; }
    let cancelled = false;
    setFileResults(null); // show "Searching…" while in flight
    const t = setTimeout(async () => {
      let rows: ProjectEntry[] = [];
      try {
        const r = await bridge.searchFiles(store.currentPath, q);
        if (Array.isArray(r)) rows = r.map(x => ({ name: x.name, isDir: x.isDir, size: x.size, path: x.path, relPath: x.relPath }));
      } catch { /* host offline / stale server: fall through to empty */ }
      if (!cancelled) setFileResults(rows); // always an array — never leaves it stuck
    }, 220);
    return () => { cancelled = true; clearTimeout(t); };
  }, [filterSearch, store.sidebarMode, store.currentPath]);

  useEffect(() => {
    if (store.sidebarMode !== 'project') { setProjectResults(null); return; }
    const q = projectSearch.trim();
    if (!q || !store.projectPath) { setProjectResults(null); return; }
    let cancelled = false;
    setProjectResults(null); // show "Searching…" while in flight
    const t = setTimeout(async () => {
      let rows: ProjectEntry[] = [];
      try {
        const r = await bridge.searchFiles(store.projectPath, q);
        if (Array.isArray(r)) rows = r.map(x => ({ name: x.name, isDir: x.isDir, size: x.size, path: x.path, relPath: x.relPath }));
      } catch { /* host offline / stale server: fall through to empty */ }
      if (!cancelled) setProjectResults(rows); // always an array — never leaves it stuck
    }, 220);
    return () => { cancelled = true; clearTimeout(t); };
  }, [projectSearch, store.sidebarMode, store.projectPath]);

  const handleSearchEntryClick = (entry: ProjectEntry) => {
    if (entry.isDir) {
      // Navigate/reveal the folder and drop the query so the listing is useful.
      if (store.sidebarMode === 'files') { setFilterSearch(''); storeActions.navigateTo(entry.path); }
      else {
        setProjectSearch('');
        const root = store.projectPath.replace(/\/$/, '');
        const segSrc = entry.relPath && entry.relPath !== '.'
          ? entry.relPath
          : entry.path.replace(/\/$/, '').slice(root.length);
        const segs = segSrc.replace(/\/$/, '').split('/').filter(Boolean);
        const paths: string[] = [];
        let a = root;
        for (const s of segs) { a = `${a}/${s}`; paths.push(a); }
        // Expand synchronously inside the click batch — this mirrors the manual
        // folder toggle (which works); setting expansion from a later async
        // continuation was silently not reaching the render. Then load each
        // folder's children async and queue the scroll.
        setExpandedFolders(prev => { const next = new Set(prev); paths.forEach(p => next.add(p)); return next; });
        void (async () => {
          for (const p of paths) {
            if (!folderChildren[p]) {
              try {
                const kids = await listFolder(p);
                setFolderChildren(prev => (prev[p] ? prev : { ...prev, [p]: kids }));
              } catch { /* noop */ }
            }
          }
          setRevealPath(paths[paths.length - 1] || root);
        })();
      }
      return;
    }
    storeActions.openFileByPath(entry.path);
  };

  // After a search jump the ancestors are expanded (above); scroll the hit into
  // view and flash it. The node only exists once the revealed branch has
  // re-rendered AND the taller tree has laid out, so poll across ~1.2s. Match
  // by walking [data-tree-path] nodes (avoids CSS.escape/attribute quirks) and
  // scroll the list container directly instead of scrollIntoView, which can
  // scroll an outer ancestor and land wrong for a deep node.
  useEffect(() => {
    if (!revealPath) return;
    let cancelled = false;
    let tries = 0;
    let timer: ReturnType<typeof setTimeout> | null = null;
    const attempt = () => {
      if (cancelled) return;
      const container = projectTreeRef.current;
      const all = container ? Array.from(container.querySelectorAll<HTMLElement>('[data-tree-path]')) : [];
      const node = all.find(el => el.getAttribute('data-tree-path') === revealPath);
      if (node && container) {
        const cRect = container.getBoundingClientRect();
        const nRect = node.getBoundingClientRect();
        container.scrollTop += (nRect.top - cRect.top) - (container.clientHeight / 2 - nRect.height / 2);
        node.classList.add('tree-item-revealed');
        setTimeout(() => node.classList.remove('tree-item-revealed'), 1200);
        setRevealPath(null);
        return;
      }
      if (tries++ < 40) { timer = setTimeout(attempt, 30); return; }
      setRevealPath(null);
    };
    timer = setTimeout(attempt, 30);
    return () => { cancelled = true; if (timer) clearTimeout(timer); };
  }, [revealPath]);

  // The exact, bounded set of directories the UI can currently see: the active
  // listing, any expanded project folders, and the parent of every open file.
  // Handed to the host inotify watcher (non-recursive) so it monitors just
  // these — small enough that no tree size can exhaust inotify watches.
  const visibleWatchDirs = (): string[] => {
    const dirs = new Set<string>();
    if (store.sidebarMode === 'project') { if (store.projectPath) dirs.add(store.projectPath); expandedFolders.forEach(d => dirs.add(d)); }
    else if (store.currentPath) dirs.add(store.currentPath);
    store.panes.forEach(p => { if (p.path) dirs.add(p.path.slice(0, p.path.lastIndexOf('/')) || '/'); });
    return Array.from(dirs);
  };

  // (Re)point the host watcher whenever the visible set changes.
  const panePathsKey = store.panes.map(p => p.path || '').join('|');
  useEffect(() => {
    void bridge.watchPaths(visibleWatchDirs());
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [store.sidebarMode, store.currentPath, store.projectPath, expandedFolders, panePathsKey]);

  // Explorer auto-refresh (mtime fallback): reload any visible folder whose
  // mtime moved since we last listed it. Runs regardless of focus; the inotify
  // fast path (below) usually beats it, but this covers a missing inotifywait.
  useEffect(() => {
    const pollDirs = async () => {
      const dirs = store.sidebarMode === 'project'
        ? Array.from(new Set([store.projectPath, ...expandedFolders].filter(Boolean)))
        : [store.currentPath].filter(Boolean) as string[];
      if (!dirs.length) return;
      let res: Record<string, number>;
      try { res = await bridge.statFiles([], dirs); } catch { return; }
      for (const d of dirs) {
        const m = res[d];
        if (!m) { delete dirMtimeRef.current[d]; continue; }
        const prev = dirMtimeRef.current[d];
        if (prev === undefined) { dirMtimeRef.current[d] = m; continue; }
        if (m === prev) continue;
        dirMtimeRef.current[d] = m;
        if (store.sidebarMode === 'files') { await storeActions.refreshDirectory(); }
        else { try { applyFolderEntries(d, await listFolder(d)); } catch { /* noop */ } }
      }
    };
    pollDirs();
    const id = setInterval(pollDirs, 5000);
    window.addEventListener('focus', pollDirs);
    return () => { clearInterval(id); window.removeEventListener('focus', pollDirs); };
  }, [store.sidebarMode, store.currentPath, store.projectPath, expandedFolders]);

  // Apply inotify-reported changes (drained in App.handleFsEvents): refresh just
  // the dirty folders in place, preserving tree expansion.
  useEffect(() => {
    if (!store.fsRev) return;
    const dirty = store.fsDirtyDirs || {};
    const reload = async (d: string) => { try { applyFolderEntries(d, await listFolder(d)); } catch { /* noop */ } };
    if (store.sidebarMode === 'files') {
      if (dirty[store.currentPath]) void storeActions.refreshDirectory();
    } else {
      if (dirty[store.projectPath]) void reload(store.projectPath);
      expandedFolders.forEach(d => { if (dirty[d]) void reload(d); });
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [store.fsRev]);

  // Expand / collapse folder in project tree
  const toggleProjectFolder = async (folderPath: string) => {
    const next = new Set(expandedFolders);
    if (next.has(folderPath)) {
      next.delete(folderPath);
      setExpandedFolders(next);
      return;
    }

    next.add(folderPath);
    setExpandedFolders(next);

    if (!folderChildren[folderPath]) {
      setLoadingFolders(prev => new Set(prev).add(folderPath));
      try {
        const sorted = await listFolder(folderPath);
        setFolderChildren(prev => ({ ...prev, [folderPath]: sorted }));
        setStore(prev => ({ projectFiles: [...prev.projectFiles, ...sorted.filter(item => !prev.projectFiles.some(existing => existing.path === item.path))] }));

      } catch (e) {
        console.warn('Failed to load subfolder:', folderPath, e);
      } finally {
        setLoadingFolders(prev => {
          const upd = new Set(prev);
          upd.delete(folderPath);
          return upd;
        });
      }
    }
  };

  // Filtered files for Files mode
  const filteredFiles = store.directoryContent.filter(item => {
    // Filter out /var/tmp in Files mode
    if (item.path === '/var/tmp' || (store.currentPath === '/var' && item.name === 'tmp')) return false;
    if (!filterSearch.trim()) return true;
    return item.name.toLowerCase().includes(filterSearch.toLowerCase());
  });

  // Flat list of currently visible/navigable entries across Files and Project modes.
  type NavItem = {
    id: string;
    path: string;
    isDir: boolean;
    select: () => void;
  };

  const navigableItems = useMemo<NavItem[]>(() => {
    if (store.sidebarMode === 'files') {
      if (filterSearch.trim()) {
        if (!fileResults || fileResults.length === 0) return [];
        return fileResults.map(entry => ({
          id: entry.path,
          path: entry.path,
          isDir: entry.isDir,
          select: () => handleSearchEntryClick(entry),
        }));
      }
      return filteredFiles.map(item => ({
        id: item.path,
        path: item.path,
        isDir: item.type === 'folder',
        select: () => {
          if (item.type === 'folder') storeActions.navigateTo(item.path);
          else storeActions.openFileByPath(item.path);
        },
      }));
    } else {
      if (projectSearch.trim()) {
        if (!projectResults || projectResults.length === 0) return [];
        return projectResults.map(entry => ({
          id: entry.path,
          path: entry.path,
          isDir: entry.isDir,
          select: () => handleSearchEntryClick(entry),
        }));
      }
      const items: NavItem[] = [];
      const flattenProject = (entries: ProjectEntry[]) => {
        for (const entry of entries) {
          items.push({
            id: entry.path,
            path: entry.path,
            isDir: entry.isDir,
            select: () => {
              if (entry.isDir) toggleProjectFolder(entry.path);
              else storeActions.openFileByPath(entry.path);
            },
          });
          if (entry.isDir && expandedFolders.has(entry.path)) {
            const kids = folderChildren[entry.path] || [];
            flattenProject(kids);
          }
        }
      };
      flattenProject(projectFiles);
      return items;
    }
  }, [
    store.sidebarMode,
    filterSearch,
    fileResults,
    filteredFiles,
    projectSearch,
    projectResults,
    projectFiles,
    expandedFolders,
    folderChildren,
  ]);

  // ── Right-side preview pane ──────────────────────────────────────────────
  // Mirrors the workspace file dialog preview and follows the keyboard/click
  // highlight (selectedPath), so it always describes the row that the context
  // menu and Delete key act on. Size is enriched from whichever list currently
  // holds the entry, since the nav items only carry path + kind.
  const previewEntry = useMemo(() => {
    if (!selectedPath) return null;
    const item = navigableItems.find(it => it.id === selectedPath);
    if (!item) return null;
    const src =
      fileResults?.find(e => e.path === item.path)
      ?? projectResults?.find(e => e.path === item.path)
      ?? projectFiles.find(e => e.path === item.path)
      ?? Object.values(folderChildren).flat().find(e => e.path === item.path)
      ?? filteredFiles.find(i => i.path === item.path);
    return {
      name: item.path.split('/').filter(Boolean).pop() || item.path,
      isDir: item.isDir,
      size: Number((src as { size?: number } | undefined)?.size) || 0,
      path: item.path,
    };
  }, [selectedPath, navigableItems, fileResults, projectResults, projectFiles, folderChildren, filteredFiles]);

  const previewExt = previewEntry ? extOfPreview(previewEntry.name) : '';
  const previewIsImg = Boolean(previewEntry && !previewEntry.isDir && PREVIEW_IMAGE_EXTS.has(previewExt));
  const previewIsVid = Boolean(previewEntry && !previewEntry.isDir && PREVIEW_VIDEO_EXTS.has(previewExt));
  const previewIsAud = Boolean(previewEntry && !previewEntry.isDir && PREVIEW_AUDIO_EXTS.has(previewExt));
  const previewIsOffice = Boolean(previewEntry && !previewEntry.isDir && officePreviewKind(previewExt));

  const [previewText, setPreviewText] = useState('');
  const [previewError, setPreviewError] = useState('');
  const [previewLoading, setPreviewLoading] = useState(false);

  // Text sniffing is keyed on the path so re-renders of the surrounding lists
  // don't refetch; media/directories never hit the bridge at all.
  const previewPath = previewEntry?.path ?? '';
  const previewIsDir = Boolean(previewEntry?.isDir);
  const previewSize = previewEntry?.size ?? 0;
  useEffect(() => {
    if (!previewPath || previewIsDir || previewIsImg || previewIsVid || previewIsAud) {
      setPreviewText('');
      setPreviewError('');
      setPreviewLoading(false);
      return;
    }
    // Office/PDF get a real import render via OfficeMiniPreview; the text sniff
    // would only read binary garbage, so skip it here.
    if (previewIsOffice) {
      setPreviewText('');
      setPreviewError('');
      setPreviewLoading(false);
      return;
    }
    if (previewSize > 512 * 1024) {
      setPreviewText('');
      setPreviewError('Binary or large file — preview skipped');
      setPreviewLoading(false);
      return;
    }
    let cancelled = false;
    setPreviewLoading(true);
    setPreviewError('');
    bridge
      .readFile(previewPath, 0, 120)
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
    return () => { cancelled = true; };
  }, [previewPath, previewIsDir, previewSize, previewIsImg, previewIsVid, previewIsAud, previewIsOffice]);

  // Keep selection valid as items change; scroll newly selected items into view.
  useEffect(() => {
    if (selectedPath && !navigableItems.some(item => item.id === selectedPath)) {
      setSelectedPath(null);
    }
  }, [navigableItems, selectedPath]);

  useEffect(() => {
    if (!selectedPath || !sidebarPanelRef.current) return;
    const el = Array.from(sidebarPanelRef.current.querySelectorAll<HTMLElement>('[data-nav-path]'))
      .find(node => node.getAttribute('data-nav-path') === selectedPath);
    if (el) {
      el.scrollIntoView({ block: 'nearest', inline: 'nearest' });
    }
  }, [selectedPath]);

  // When sidebar is opened or mode changes, auto-focus the active sub-tab's search input
  // and ensure keyboard navigation is ready right from the start.
  useEffect(() => {
    if (!store.sidebarVisible) {
      // Explicitly blur any input inside sidebar when sidebar is hidden so focus releases
      const ae = document.activeElement as HTMLElement | null;
      if (ae && (sidebarPanelRef.current?.contains(ae) || ae.tagName === 'INPUT')) {
        ae.blur();
      }
      return;
    }
    const timer = setTimeout(() => {
      const input = store.sidebarMode === 'project' ? projectSearchInputRef.current : fileSearchInputRef.current;
      if (input) {
        input.focus();
      }
      if (navigableItems.length > 0) {
        setSelectedPath(prev => (prev && navigableItems.some(it => it.id === prev) ? prev : navigableItems[0].id));
      }
    }, 50);
    return () => clearTimeout(timer);
  }, [store.sidebarVisible, store.sidebarMode, navigableItems.length]);

  // Restore focus to the sidebar when requested (e.g. after PasswordPromptDialog closes on a sidebar action)
  useEffect(() => {
    if (store.sidebarFocusToken > 0 && store.sidebarVisible) {
      const activeInput = store.sidebarMode === 'project' ? projectSearchInputRef.current : fileSearchInputRef.current;
      if (activeInput) {
        activeInput.focus();
      } else if (sidebarPanelRef.current) {
        sidebarPanelRef.current.focus();
      }
    }
  }, [store.sidebarFocusToken, store.sidebarVisible, store.sidebarMode]);

  const handleKeyDown = (e: React.KeyboardEvent) => {
    const isModifier = e.ctrlKey || e.metaKey || e.altKey;
    const isTargetInput = (e.target as HTMLElement)?.tagName === 'INPUT';

    // Escape leaves multi-select (checked rows are discarded, normal clicking resumes).
    if (e.key === 'Escape' && selectMode) {
      e.preventDefault();
      e.stopPropagation();
      clearSelection();
      return;
    }

    if ((e.ctrlKey || e.metaKey) && !e.altKey && e.key.toLowerCase() === 'h') {
      e.preventDefault();
      e.stopPropagation();
      if (store.sidebarMode === 'project') {
        storeActions.toggleProjectDotfiles();
      } else {
        storeActions.toggleDotfiles();
      }
      return;
    }

    // If typing a regular character or backspace while inside sidebar (even when input not focused),
    // focus the active sub-tab's search input so text begins showing immediately.
    if (!isModifier && !isTargetInput) {
      if (e.key.length === 1) {
        e.preventDefault();
        const activeInput = store.sidebarMode === 'project' ? projectSearchInputRef.current : fileSearchInputRef.current;
        if (activeInput) {
          activeInput.focus();
          if (store.sidebarMode === 'project') {
            setProjectSearch(prev => prev + e.key);
          } else {
            setFilterSearch(prev => prev + e.key);
          }
        }
        return;
      }
      if (e.key === 'Backspace') {
        e.preventDefault();
        const activeInput = store.sidebarMode === 'project' ? projectSearchInputRef.current : fileSearchInputRef.current;
        if (activeInput) {
          activeInput.focus();
          if (store.sidebarMode === 'project') {
            setProjectSearch(prev => prev.slice(0, -1));
          } else {
            setFilterSearch(prev => prev.slice(0, -1));
          }
        }
        return;
      }
    }

    if (e.key === 'Escape') {
      if (filterSearch || projectSearch) {
        e.preventDefault();
        setFilterSearch('');
        setProjectSearch('');
        setSelectedPath(null);
      }
      return;
    }

    // Delete key removes the keyboard-highlighted tree entry through the same
    // pendingDelete -> confirm -> rm -rf flow as the right-click menu. Arrow-key
    // navigation keeps DOM focus inside the auto-focused search input, so the key
    // must be honoured there too; it only defers to text editing while the search
    // box actually holds a query.
    if (e.key === 'Delete' && selectedPath) {
      const activeSearch = store.sidebarMode === 'project' ? projectSearch : filterSearch;
      if (!activeSearch.trim()) {
        const item = navigableItems.find(it => it.id === selectedPath);
        if (item) {
          e.preventDefault();
          e.stopPropagation();
          setPendingDelete([{
            name: item.path.split('/').pop() || item.path,
            isDir: item.isDir,
            path: item.path,
          }]);
          return;
        }
      }
    }

    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp' && e.key !== 'Enter') {
      return;
    }

    if (navigableItems.length === 0) return;

    if (e.key === 'ArrowDown') {
      e.preventDefault();
      const currIdx = selectedPath ? navigableItems.findIndex(it => it.id === selectedPath) : -1;
      const nextIdx = currIdx < 0 ? 0 : Math.min(currIdx + 1, navigableItems.length - 1);
      setSelectedPath(navigableItems[nextIdx].id);
    } else if (e.key === 'ArrowUp') {
      e.preventDefault();
      const currIdx = selectedPath ? navigableItems.findIndex(it => it.id === selectedPath) : -1;
      if (currIdx <= 0) {
        setSelectedPath(navigableItems[0].id);
      } else {
        const prevIdx = Math.max(currIdx - 1, 0);
        setSelectedPath(navigableItems[prevIdx].id);
      }
    } else if (e.key === 'Enter') {
      e.preventDefault();
      const currIdx = selectedPath ? navigableItems.findIndex(it => it.id === selectedPath) : -1;
      const target = currIdx >= 0 ? navigableItems[currIdx] : navigableItems[0];
      if (target) {
        target.select();
      }
    }
  };

  const breadcrumbs = storeActions.getBreadcrumbs();

  const handlePickProjectFolder = async () => {
    try {
      const picked = await bridge.openFileDialog({ directory: true, currentFolder: store.projectPath, origin: 'sidebar' });
      if (picked) {
        setStore({ projectPath: picked });
        loadProjectDir(picked);
      }
    } catch (e) {
      console.warn('Dialog cancelled:', e);
    }
  };

  const isFileInContext = (path: string): boolean => {
    return store.contextFiles.some(f => f.path === path) || store.contextImages.some(i => i.path === path);
  };

  const handleToggleContext = (e: React.MouseEvent, path: string, name: string) => {
    e.stopPropagation();
    const ext = name.split('.').pop()?.toLowerCase() || '';
    const isImg = ['png', 'jpg', 'jpeg', 'webp', 'svg', 'gif'].includes(ext);

    if (isImg) {
      if (store.contextImages.some(i => i.path === path)) {
        storeActions.removeContextImage(path);
      } else {
        storeActions.addContextImage({ path, data: `file://${path}` });
      }
    } else {
      if (store.contextFiles.some(f => f.path === path)) {
        storeActions.removeContextFile(path);
      } else {
        storeActions.addContextFile({ path, name });
      }
    }
  };

  // If the workspace file dialog is already open when the sidebar opens or
  // switches tabs, sync the active sidebar tab's hidden-files flag to match it.
  useEffect(() => {
    if (!store.sidebarVisible || store.dialogShowHidden === null) return;
    if (store.sidebarMode === 'project') {
      if (store.showProjectDotfiles !== store.dialogShowHidden) {
        setStore({ showProjectDotfiles: store.dialogShowHidden });
      }
    } else {
      if (store.showDotfiles !== store.dialogShowHidden) {
        setStore({ showDotfiles: store.dialogShowHidden });
        storeActions.refreshDirectory();
      }
    }
  }, [store.sidebarVisible, store.sidebarMode]);

  // Leading checkbox shown on every row while multi-selecting. Clicking it (or the
  // row) toggles membership; the row's normal open/navigate action is suppressed.
  const selectBox = (entry: ProjectEntry): React.ReactNode =>
    selectMode ? (
      <span
        className="tree-check"
        onClick={(e) => { e.stopPropagation(); toggleSelected(entry); }}
        title="Toggle selection"
      >
        {selected.has(entry.path) ? <CheckSquare size={14} className="tree-check-on" /> : <Square size={14} className="tree-check-off" />}
      </span>
    ) : null;

  const renderProjectEntry = (entry: ProjectEntry, depth: number): React.ReactNode => {
    if (!store.showProjectDotfiles && entry.name.startsWith('.')) {
      return null;
    }
    const isExpanded = expandedFolders.has(entry.path);
    const isLoading = loadingFolders.has(entry.path);
    const children = folderChildren[entry.path] || [];
    const inContext = isFileInContext(entry.path);

    if (projectSearch.trim() && !entry.isDir && !entry.name.toLowerCase().includes(projectSearch.toLowerCase())) {
      return null;
    }

    return (
      <React.Fragment key={entry.path}>
        <div
          className={`sidebar-tree-item ${selectedPath === entry.path ? 'keyboard-selected' : ''}${selectMode && selected.has(entry.path) ? ' is-checked' : ''}`}
          data-tree-path={entry.path}
          data-nav-path={entry.path}
          style={{ paddingLeft: `${8 + depth * 12}px` }}
          onContextMenu={(event) => { event.preventDefault(); event.stopPropagation(); setContextMenu({ x: event.clientX, y: event.clientY, entry }); }}
          onClick={() => {
            if (selectMode) { toggleSelected(entry); sidebarPanelRef.current?.focus({ preventScroll: true }); return; }
            setSelectedPath(entry.path);
            sidebarPanelRef.current?.focus({ preventScroll: true });
            if (entry.isDir) toggleProjectFolder(entry.path);
            else storeActions.openFileByPath(entry.path);
          }}
        >
          {entry.isDir ? (
            isExpanded ? <ChevronDown size={11} className="tree-arrow" /> : <ChevronRight size={11} className="tree-arrow" />
          ) : (
            <span className="tree-arrow-spacer" />
          )}

          {selectBox(entry)}

          {entry.isDir ? (
            isExpanded ? <FolderOpen size={13} color="var(--accent-yellow)" /> : <Folder size={13} color="var(--accent-yellow)" />
          ) : (
            getFileIcon(entry.name, false)
          )}

          <span className="tree-item-label" title={entry.path}>{entry.name}</span>

          {!entry.isDir && fileStatusClass(entry.path, store.gitStatus, store.errorFiles) && (
            <span
              className={`tree-status-badge ${fileStatusClass(entry.path, store.gitStatus, store.errorFiles)}`}
              title={fileStatusLetter(entry.path, store.gitStatus, store.errorFiles) === '!' ? 'Syntax error' : `Git: ${store.gitStatus[entry.path]}`}
            >
              {fileStatusLetter(entry.path, store.gitStatus, store.errorFiles)}
            </span>
          )}

          {entry.isDir && folderStatus[entry.path] && (
            <span
              className={`tree-status-folder status-${folderStatus[entry.path].kind}`}
              title={`${folderStatus[entry.path].count} changed within (${folderStatus[entry.path].kind})`}
            >
              {folderStatus[entry.path].count > 1 && (
                <span className="tree-status-count">{folderStatus[entry.path].count}</span>
              )}
              <span className="tree-status-dot" />
            </span>
          )}

          {isLoading && <RefreshCw size={10} className="spin" />}
          {!entry.isDir && <span className="tree-item-size">{formatSize(entry.size)}</span>}

          {!entry.isDir && (
            <button
              type="button"
              className={`item-context-btn ${inContext ? 'active' : ''}`}
              onClick={(e) => handleToggleContext(e, entry.path, entry.name)}
              title={inContext ? 'Remove from agent context' : 'Add to agent context'}
            >
              {inContext ? <Check size={10} /> : <Plus size={10} />}
            </button>
          )}
        </div>

        {entry.isDir && isExpanded && children.map(child => renderProjectEntry(child, depth + 1))}
      </React.Fragment>
    );
  };

  const projectFolderName = store.projectPath.split('/').filter(Boolean).pop() || 'Project';

  return (
    <div
      className="sidebar-inner-panel"
      ref={sidebarPanelRef}
      tabIndex={0}
      onKeyDown={handleKeyDown}
    >
      {/* Right resize handle */}
      <div className="resize-handle resize-handle-right" onMouseDown={startResize} />

      {/* Mode switcher tabs (CandyCode style) */}
      <div className="sidebar-mode-header">
        <div className="sidebar-mode-switcher">
          <button
            type="button"
            className={`mode-btn ${store.sidebarMode === 'files' ? 'active' : ''}`}
            onClick={() => setStore({ sidebarMode: 'files' })}
          >
            <Home size={12} />
            <span>Files</span>
          </button>
          <button
            type="button"
            className={`mode-btn ${store.sidebarMode === 'project' ? 'active' : ''}`}
            onClick={() => setStore({ sidebarMode: 'project' })}
          >
            <Folder size={12} />
            <span>Project</span>
          </button>
        </div>

      </div>

      <div className="sidebar-body-row">
      {store.sidebarMode === 'files' ? (
        /* Files Mode */
        <div className="sidebar-files-mode">
          {/* Navigation action bar */}
          <div className="sidebar-nav-actions">
            <button type="button" className="nav-btn" onClick={() => storeActions.goHome()} title="Home directory">
              <Home size={13} />
            </button>
            <button
              type="button"
              className="nav-btn"
              onClick={() => storeActions.navigateBack()}
              disabled={store.historyIndex <= 0}
              title="Navigate back"
            >
              <ChevronLeft size={13} />
            </button>
            <button
              type="button"
              className="nav-btn"
              onClick={() => storeActions.navigateForward()}
              disabled={store.historyIndex >= store.navigationHistory.length - 1}
              title="Navigate forward"
            >
              <ChevronRight size={13} />
            </button>
            <button type="button" className="nav-btn" onClick={() => storeActions.navigateUp()} title="Parent directory">
              <ChevronUp size={13} />
            </button>
            <button
              type="button"
              className={`nav-btn ${store.showDotfiles ? 'active' : ''}`}
              onClick={() => storeActions.toggleDotfiles()}
              title={store.showDotfiles ? 'Hide hidden files (Ctrl+H)' : 'Show hidden files (Ctrl+H)'}
            >
              {store.showDotfiles ? <Eye size={13} /> : <EyeOff size={13} />}
            </button>
          </div>

          {/* Storage / drives strip — scrollable row of mounted and external devices */}
          <StorageStrip onNavigate={(mp) => storeActions.navigateTo(mp)} />

          {/* Breadcrumbs path */}
          <div className="sidebar-breadcrumbs" ref={breadcrumbsRef}>
            {breadcrumbs.map((crumb, idx) => (
              <span key={crumb.path} className="breadcrumb-segment-wrap">
                {idx > 0 && <span className="breadcrumb-separator">/</span>}
                <button
                  type="button"
                  className="breadcrumb-segment"
                  onClick={() => storeActions.navigateTo(crumb.path)}
                  title={crumb.path}
                >
                  {crumb.name}
                </button>
              </span>
            ))}
          </div>

          {/* Search filter input */}
          <div className="sidebar-search-bar">
            <Search size={12} className="sidebar-search-icon" />
            <input
              ref={fileSearchInputRef}
              type="text"
              placeholder="Search files..."
              value={filterSearch}
              onChange={(e) => setFilterSearch(e.target.value)}
              className="sidebar-search-input"
            />
            {filterSearch && (
              <button type="button" className="clear-search-btn" onClick={() => setFilterSearch('')}>
                <X size={11} />
              </button>
            )}
          </div>

          {/* Files List */}
          <div className="sidebar-items-list">
            {filterSearch.trim() ? (
              fileResults === null ? (
                <div className="sidebar-empty-notice">Searching…</div>
              ) : fileResults.length === 0 ? (
                <div className="sidebar-empty-notice">No matches in this folder</div>
              ) : (
                <>
                  <div className="sidebar-search-section-label">Matches (recursive)</div>
                  {fileResults.map(entry => (
                    <div
                      key={entry.path}
                      data-nav-path={entry.path}
                      className={`sidebar-file-row sidebar-search-row ${selectedPath === entry.path ? 'keyboard-selected' : ''}${selectMode && selected.has(entry.path) ? ' is-checked' : ''}`}
                      onClick={() => {
                        if (selectMode) { toggleSelected(entry); sidebarPanelRef.current?.focus({ preventScroll: true }); return; }
                        setSelectedPath(entry.path);
                        sidebarPanelRef.current?.focus({ preventScroll: true });
                        handleSearchEntryClick(entry);
                      }}
                      onContextMenu={(event) => { event.preventDefault(); event.stopPropagation(); setContextMenu({ x: event.clientX, y: event.clientY, entry }); }}
                      title={entry.path}
                    >
                      {selectBox(entry)}
                      {getFileIcon(entry.name, entry.isDir)}
                      <span className="file-row-name">{entry.name}</span>
                      <span className="file-row-relpath">{entry.relPath}</span>
                    </div>
                  ))}
                </>
              )
            ) : filteredFiles.length === 0 ? (
              <div className="sidebar-empty-notice">No files found</div>
            ) : (
              filteredFiles.map(item => {
                const inContext = isFileInContext(item.path);
                const opEntry: ProjectEntry = { name: item.name, isDir: item.type === 'folder', size: item.size || 0, path: item.path };
                return (
                  <div
                    key={item.path}
                    data-nav-path={item.path}
                    className={`sidebar-file-row ${selectedPath === item.path ? 'keyboard-selected' : ''}${selectMode && selected.has(item.path) ? ' is-checked' : ''}`}
                    onClick={() => {
                      if (selectMode) { toggleSelected(opEntry); sidebarPanelRef.current?.focus({ preventScroll: true }); return; }
                      setSelectedPath(item.path);
                      sidebarPanelRef.current?.focus({ preventScroll: true });
                      if (item.type === 'folder') {
                        storeActions.navigateTo(item.path);
                      } else {
                        storeActions.openFileByPath(item.path);
                      }
                    }}
                    onContextMenu={(event) => { event.preventDefault(); event.stopPropagation(); setContextMenu({ x: event.clientX, y: event.clientY, entry: opEntry }); }}
                  >
                    {selectBox(opEntry)}
                    {getFileIcon(item.name, item.type === 'folder')}
                    <span className="file-row-name" title={item.path}>{item.name}</span>
                    {item.type === 'file' && <span className="file-row-size">{formatSize(item.size)}</span>}

                    {item.type === 'file' && (
                      <button
                        type="button"
                        className={`item-context-btn ${inContext ? 'active' : ''}`}
                        onClick={(e) => handleToggleContext(e, item.path, item.name)}
                        title={inContext ? 'Remove from agent context' : 'Add to agent context'}
                      >
                        {inContext ? <Check size={10} /> : <Plus size={10} />}
                      </button>
                    )}
                  </div>
                );
              })
            )}
          </div>
        </div>
      ) : (
        /* Project Mode */
        <div className="sidebar-project-mode">
          {/* Project header */}
          <div className="project-root-bar">
            <div className="project-root-info" title={store.projectPath}>
              <Folder size={13} color="var(--accent-cyan)" />
              <span className="project-root-name">{projectFolderName}</span>
            </div>
            <div className="project-actions">
              <button
                type="button"
                className={`nav-btn ${store.showProjectDotfiles ? 'active' : ''}`}
                onClick={() => storeActions.toggleProjectDotfiles()}
                title={store.showProjectDotfiles ? 'Hide hidden files (Ctrl+H)' : 'Show hidden files (Ctrl+H)'}
              >
                {store.showProjectDotfiles ? <Eye size={13} /> : <EyeOff size={13} />}
              </button>
              <button type="button" className="nav-btn" onClick={handlePickProjectFolder} title="Open project folder...">
                <FolderSearch size={13} />
              </button>
            </div>
          </div>

          {/* Search filter in project */}
          <div className="sidebar-search-bar">
            <Search size={12} className="sidebar-search-icon" />
            <input
              ref={projectSearchInputRef}
              type="text"
              placeholder="Search project..."
              value={projectSearch}
              onChange={(e) => setProjectSearch(e.target.value)}
              className="sidebar-search-input"
            />
            {projectSearch && (
              <button type="button" className="clear-search-btn" onClick={() => setProjectSearch('')}>
                <X size={11} />
              </button>
            )}
          </div>

          {/* Project tree */}
          <div className="sidebar-items-list" ref={projectTreeRef}>
            {projectSearch.trim() ? (
              projectResults === null ? (
                <div className="sidebar-empty-notice">Searching…</div>
              ) : projectResults.length === 0 ? (
                <div className="sidebar-empty-notice">No matches in project</div>
              ) : (
                <>
                  <div className="sidebar-search-section-label">Matches (recursive)</div>
                  {projectResults
                    .filter(entry => store.showProjectDotfiles || !entry.name.startsWith('.'))
                    .map(entry => (
                    <div
                      key={entry.path}
                      data-nav-path={entry.path}
                      className={`sidebar-file-row sidebar-search-row ${selectedPath === entry.path ? 'keyboard-selected' : ''}${selectMode && selected.has(entry.path) ? ' is-checked' : ''}`}
                      onClick={() => {
                        if (selectMode) { toggleSelected(entry); sidebarPanelRef.current?.focus({ preventScroll: true }); return; }
                        setSelectedPath(entry.path);
                        sidebarPanelRef.current?.focus({ preventScroll: true });
                        handleSearchEntryClick(entry);
                      }}
                      onContextMenu={(event) => { event.preventDefault(); event.stopPropagation(); setContextMenu({ x: event.clientX, y: event.clientY, entry }); }}
                      title={entry.path}
                    >
                      {selectBox(entry)}
                      {getFileIcon(entry.name, entry.isDir)}
                      <span className="file-row-name">{entry.name}</span>
                      <span className="file-row-relpath">{entry.relPath}</span>
                    </div>
                  ))}
                </>
              )
            ) : projectFiles.length === 0 && !loadingProject ? (
              <div className="sidebar-empty-notice">No files in project</div>
            ) : (
              projectFiles.map(entry => renderProjectEntry(entry, 0))
            )}
          </div>
        </div>
      )}
        {/* Fixed-width preview for the highlighted entry (Files + Project tabs) */}
        <aside className="sidebar-preview-pane">
          {!previewEntry ? (
            <div className="ws-fd-preview-empty">
              <FolderOpen size={22} color="var(--text-muted)" />
              <span>Select a file or folder to preview</span>
            </div>
          ) : previewEntry.isDir ? (
            <div className="ws-fd-preview-meta">
              <Folder size={30} color="var(--accent-yellow)" />
              <div className="ws-fd-preview-name">{previewEntry.name}</div>
              <div className="ws-fd-preview-sub">Folder</div>
              <div className="ws-fd-preview-path">{previewEntry.path}</div>
            </div>
          ) : previewIsImg ? (
            <div className="ws-fd-preview-media-wrap">
              <img src={getMediaUrl(previewEntry.path)} alt={previewEntry.name} className="ws-fd-preview-img" />
              <div className="ws-fd-preview-caption">
                <span>{previewEntry.name}</span>
                <span>{formatSize(previewEntry.size)}</span>
              </div>
            </div>
          ) : previewIsVid ? (
            <div className="ws-fd-preview-media-wrap">
              <video src={getMediaUrl(previewEntry.path)} controls muted className="ws-fd-preview-video" />
              <div className="ws-fd-preview-caption">
                <span>{previewEntry.name}</span>
                <span>{formatSize(previewEntry.size)}</span>
              </div>
            </div>
          ) : previewIsAud ? (
            <div className="ws-fd-preview-meta">
              <Music size={26} color="var(--accent-green)" />
              <div className="ws-fd-preview-name">{previewEntry.name}</div>
              <audio src={getMediaUrl(previewEntry.path)} controls style={{ width: '100%', marginTop: '8px' }} />
            </div>
          ) : previewIsOffice ? (
            <div className="ws-fd-preview-text-wrap">
              <div className="ws-fd-preview-caption">
                <span>{previewEntry.name}</span>
                <span>{formatSize(previewEntry.size)}</span>
              </div>
              <React.Suspense fallback={null}>
                <OfficeMiniPreview path={previewEntry.path} ext={previewExt} size={previewEntry.size} />
              </React.Suspense>
            </div>
          ) : (
            <div className="ws-fd-preview-text-wrap">
              <div className="ws-fd-preview-caption">
                <span>{previewEntry.name}</span>
                <span>{formatSize(previewEntry.size)}</span>
              </div>
              {previewLoading ? (
                <div className="sidebar-empty-notice">Loading…</div>
              ) : previewError ? (
                <div className="ws-fd-preview-empty">{previewError}</div>
              ) : (
                <pre className="ws-fd-preview-pre">{previewText || '(empty file)'}</pre>
              )}
            </div>
          )}
        </aside>
      </div>
      {contextMenu && createPortal(
        (() => {
          const flipUp = contextMenu.y + 240 > window.innerHeight;
          const posStyle: React.CSSProperties = {
            left: Math.min(contextMenu.x, Math.max(8, window.innerWidth - 190)),
            ...(flipUp
              ? { bottom: Math.max(8, window.innerHeight - contextMenu.y) }
              : { top: Math.max(8, contextMenu.y) }),
          };
          const cm = contextMenu.entry;
          const cmChecked = selected.has(cm.path);
          return (
            <div className="agent-context-menu tab-context-menu" style={posStyle} onPointerDown={(event) => event.stopPropagation()} onContextMenu={(event) => event.preventDefault()}>
              {selectMode ? (
                <>
                  <div className="menu-section-label">{selected.size} selected</div>
                  <button onClick={() => void runFileAction('copy')}><Copy size={12} /> Copy to...</button>
                  <button onClick={() => void runFileAction('move')}><Move size={12} /> Move to...</button>
                  <button className="danger" onClick={() => void runFileAction('delete')}><Trash2 size={12} /> Delete</button>
                  <div className="menu-separator" />
                  <button onClick={() => { setContextMenu(null); toggleSelected(cm); }}>
                    {cmChecked ? <CheckSquare size={12} /> : <Square size={12} /> } {cmChecked ? 'Uncheck this row' : 'Check this row'}
                  </button>
                  <button onClick={() => { setContextMenu(null); clearSelection(); }}><X size={12} /> Done selecting</button>
                </>
              ) : (
                <>
                  <button onClick={() => void runFileAction('copy')}><Copy size={12} /> Copy to...</button>
                  <button onClick={() => void runFileAction('move')}><Move size={12} /> Move to...</button>
                  <button onClick={() => void runFileAction('copy-path')}><Clipboard size={12} /> Copy path</button>
                  <div className="menu-separator" />
                  <button onClick={() => void runFileAction('rename')}><PenLine size={12} /> Rename</button>
                  <button className="danger" onClick={() => void runFileAction('delete')}><Trash2 size={12} /> Delete</button>
                  <div className="menu-separator" />
                  <button onClick={() => { setContextMenu(null); beginSelect(cm); }}><ListChecks size={12} /> Select</button>
                </>
              )}
            </div>
          );
        })(),
        document.body,
      )}
      {pendingDelete && createPortal(
        <div className="agent-dialog-overlay" onPointerDown={() => { setPendingDelete(null); storeActions.focusSidebar(); }}>
          <div className="agent-dialog" onPointerDown={(event) => event.stopPropagation()}>
            <div className="agent-dialog-title">
              {pendingDelete.length > 1 ? `Delete ${pendingDelete.length} items?` : `Delete ${pendingDelete[0].isDir ? 'folder' : 'file'}?`}
            </div>
            <div className="agent-dialog-body">
              <span className="agent-dialog-name">{pendingDelete.map((e) => e.name).join(', ')}</span>
              <span className="agent-dialog-hint">
                {pendingDelete.length > 1
                  ? 'This removes all of them from disk, folders included. This can’t be undone.'
                  : pendingDelete[0].isDir
                    ? 'This recursively removes the folder and everything in it.'
                    : 'This removes it from disk. This can’t be undone.'}
              </span>
            </div>
            <div className="agent-dialog-actions">
              <button type="button" className="agent-dialog-btn" onClick={() => { setPendingDelete(null); storeActions.focusSidebar(); }}>Cancel</button>
              <button type="button" autoFocus className="agent-dialog-btn danger" onClick={() => { void confirmDelete(); storeActions.focusSidebar(); }}>Delete</button>
            </div>
          </div>
        </div>,
        document.body,
      )}
      <RenameDialog
        open={pendingRename !== null}
        initialName={pendingRename?.name ?? ''}
        title={pendingRename?.isDir ? 'Rename folder' : 'Rename file'}
        onCancel={() => setPendingRename(null)}
        onSubmit={(newName) => void confirmRename(newName)}
      />
      <ConflictConfirmDialog
        open={pendingConflict !== null}
        action={pendingConflict?.action ?? 'copy'}
        conflicts={pendingConflict?.conflicts ?? []}
        onCancel={() => { setPendingConflict(null); storeActions.focusSidebar(); }}
        onConfirm={() => { void commitConflict(); storeActions.focusSidebar(); }}
      />
    </div>
  );
};
