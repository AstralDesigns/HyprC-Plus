import React, { useState, useRef, useEffect } from 'react';
import { createPortal } from 'react-dom';
import {
  Menu,
  ChevronDown,
  FilePlus,
  FolderOpen,
  FolderSearch,
  Save,
  MessageSquare,
  Cpu,
  Plus,
  X,
  Code,
  FileText,
  Image as ImageIcon,
  Video,
  Music,
  Files,
  User,
  BookOpen,
  Copy,
  Check,
  Pin,
  ArrowRight,
  Lock,
  PenLine,
  TerminalSquare,
  Globe,
  Undo2,
  Redo2,
} from 'lucide-react';
import { useStore, setStore, storeActions, PRESET_MODELS, FilePane } from '../store';
import { hasActiveAgentConfig, isAgentProviderActive } from '../utils/modelLabels';
import { fileStatusClass, fileStatusLetter } from '../utils/gitStatus';
import { FileIcon } from '../utils/fileIcons';
import { RenameDialog } from './RenameDialog';
import { bridge } from '../bridge';

function getTabIcon(pane: FilePane) {
  // Same centralized per-format glyph set as the explorer (see utils/fileIcons),
  // resolved from the tab's file name so each format reads distinctly.
  return <FileIcon name={pane.name} size={12} />;
}

export const Header: React.FC = () => {
  const [store] = useStore();
  const [showDropdown, setShowDropdown] = useState(false);
  const dropdownRef = useRef<HTMLDivElement>(null);
  const tabsContainerRef = useRef<HTMLDivElement>(null);
  const [draggedId, setDraggedId] = useState<string | null>(null);
  const [dragOverId, setDragOverId] = useState<string | null>(null);
  const tabRefs = useRef<Record<string, HTMLDivElement | null>>({});
  const pointerStartRef = useRef<{ x: number; y: number; id: string } | null>(null);
  const suppressClickRef = useRef(false);

  // Tab right-click menu (replaces the Qt WebEngine native context menu).
  const [tabMenu, setTabMenu] = useState<{ x: number; y: number; paneId: string } | null>(null);

  // In-app rename prompt for the active tab's file (leaf-name swap on disk).
  const [renamePane, setRenamePane] = useState<FilePane | null>(null);

  // Dismiss the tab menu on any outside press, Escape, or tab-row scroll.
  useEffect(() => {
    if (!tabMenu) return;
    const close = () => setTabMenu(null);
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') close(); };
    window.addEventListener('pointerdown', close);
    window.addEventListener('blur', close);
    window.addEventListener('keydown', onKey);
    const onScroll = () => close();
    tabsContainerRef.current?.addEventListener('scroll', onScroll);
    return () => {
      window.removeEventListener('pointerdown', close);
      window.removeEventListener('blur', close);
      window.removeEventListener('keydown', onKey);
      tabsContainerRef.current?.removeEventListener('scroll', onScroll);
    };
  }, [tabMenu]);

  const relativeToProject = (path: string) => {
    const root = store.projectPath;
    if (root && path.startsWith(root)) {
      return path.slice(root.length).replace(/^\/+/, '') || path.split('/').pop() || path;
    }
    return path;
  };

  const runTabAction = (action: string) => {
    const id = tabMenu?.paneId;
    setTabMenu(null);
    if (!id) return;
    const pane = store.panes.find(p => p.id === id);
    switch (action) {
      case 'close': storeActions.closePane(id); break;
      case 'close-others': storeActions.closeOtherPanes(id); break;
      case 'close-right': storeActions.closePanesToRight(id); break;
      case 'close-saved': storeActions.closeSavedPanes(); break;
      case 'close-all': storeActions.closeAllPanes(); break;
      case 'copy-path': if (pane?.path) void bridge.copyToClipboard(pane.path); break;
      case 'copy-relative': if (pane?.path) void bridge.copyToClipboard(relativeToProject(pane.path)); break;
      case 'save': void storeActions.saveFile(id); break;
      case 'save-as': void storeActions.saveFileAs(id); break;
      case 'undo':
        if (store.activePaneId !== id) setStore({ activePaneId: id });
        setTimeout(() => window.dispatchEvent(new CustomEvent('agent_editor_undo')), 20);
        break;
      case 'redo':
        if (store.activePaneId !== id) setStore({ activePaneId: id });
        setTimeout(() => window.dispatchEvent(new CustomEvent('agent_editor_redo')), 20);
        break;
      case 'rename': if (pane?.path) setRenamePane(pane); break;
      case 'toggle-context': {
        if (!pane?.path) break;
        const ext = pane.name.split('.').pop()?.toLowerCase() || '';
        const isImg = ['png', 'jpg', 'jpeg', 'webp', 'svg', 'gif'].includes(ext);
        const inContext = isImg
          ? store.contextImages.some(i => i.path === pane.path)
          : store.contextFiles.some(f => f.path === pane.path);

        if (inContext) {
          if (isImg) storeActions.removeContextImage(pane.path);
          else storeActions.removeContextFile(pane.path);
        } else {
          if (isImg) storeActions.addContextImage({ path: pane.path, data: `file://${pane.path}` });
          else storeActions.addContextFile({ path: pane.path, name: pane.name });
        }
        break;
      }
    }
  };

  // Close dropdown on click outside
  useEffect(() => {
    const handleClickOutside = (event: MouseEvent) => {
      if (dropdownRef.current && !dropdownRef.current.contains(event.target as Node)) {
        setShowDropdown(false);
      }
    };
    if (showDropdown) {
      document.addEventListener('mousedown', handleClickOutside);
    }
    return () => document.removeEventListener('mousedown', handleClickOutside);
  }, [showDropdown]);

  const activeModelInfo = [...PRESET_MODELS, ...(store.customModels || [])]
    .find(m => m.id === store.activeModel) || PRESET_MODELS[0];

  const modelStatusClass =
    store.modelStatus === 'ready' ? 'ready' :
      store.modelStatus === 'downloading' ||
        store.modelStatus === 'loading' ? 'loading' :
        store.modelStatus === 'error' ? 'error' : 'idle';

  const handleWheelTabs = (e: React.WheelEvent) => {
    // Kept only as a fallback for environments where the native listener
    // below doesn't attach in time; the real fix is the useEffect listener,
    // since React's onWheel is passive by default and preventDefault() here
    // is otherwise silently ignored.
    if (tabsContainerRef.current) {
      tabsContainerRef.current.scrollLeft += e.deltaX !== 0 ? e.deltaX : e.deltaY;
    }
  };

  useEffect(() => {
    const el = tabsContainerRef.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      e.preventDefault();
      e.stopPropagation();
      el.scrollLeft += e.deltaX !== 0 ? e.deltaX : e.deltaY;
    };
    el.addEventListener('wheel', onWheel, { passive: false });
    return () => el.removeEventListener('wheel', onWheel);
  }, []);

  // Auto-scroll the tabs container to the active tab chip whenever activePaneId changes
  useEffect(() => {
    const activeId = store.activePaneId;
    if (!activeId) return;
    const scrollTab = () => {
      const el = tabRefs.current[activeId];
      if (el && tabsContainerRef.current) {
        el.scrollIntoView({ behavior: 'smooth', inline: 'nearest', block: 'nearest' });
      }
    };
    scrollTab();
    const raf = requestAnimationFrame(scrollTab);
    return () => cancelAnimationFrame(raf);
  }, [store.activePaneId, store.panes.length]);

  // Manual pointer-based tab reordering (see onPointerDown above for why
  // this isn't native HTML5 drag-and-drop). A small movement threshold
  // before "drag" actually starts keeps ordinary clicks unaffected.
  useEffect(() => {
    const DRAG_THRESHOLD = 6;
    let dragging = false;

    const hitTest = (clientX: number): string | null => {
      for (const [id, node] of Object.entries(tabRefs.current)) {
        if (!node) continue;
        const rect = node.getBoundingClientRect();
        if (clientX >= rect.left && clientX <= rect.right) return id;
      }
      return null;
    };

    const onMove = (e: PointerEvent) => {
      const start = pointerStartRef.current;
      if (!start) return;
      if (!dragging) {
        if (Math.abs(e.clientX - start.x) < DRAG_THRESHOLD && Math.abs(e.clientY - start.y) < DRAG_THRESHOLD) return;
        dragging = true;
        suppressClickRef.current = true;
        setDraggedId(start.id);
        window.getSelection()?.removeAllRanges();
        document.body.style.userSelect = 'none';
        (document.body.style as any).webkitUserSelect = 'none';
      }
      const overId = hitTest(e.clientX);
      setDragOverId(overId && overId !== start.id ? overId : null);
    };

    const onUp = () => {
      document.body.style.userSelect = '';
      (document.body.style as any).webkitUserSelect = '';
      const start = pointerStartRef.current;
      pointerStartRef.current = null;
      if (dragging && start) {
        setDragOverId(current => {
          if (current && current !== start.id) storeActions.reorderPanes(start.id, current);
          return null;
        });
      }
      dragging = false;
      setDraggedId(null);
      // Swallow the click that follows a real drag; let a plain click
      // (no movement past the threshold) through normally.
      if (suppressClickRef.current) {
        setTimeout(() => { suppressClickRef.current = false; }, 0);
      }
    };

    window.addEventListener('pointermove', onMove);
    window.addEventListener('pointerup', onUp);
    return () => {
      window.removeEventListener('pointermove', onMove);
      window.removeEventListener('pointerup', onUp);
    };
  }, []);

  const handleNewFile = () => {
    setShowDropdown(false);
    storeActions.createNewFile();
  };

  const handleOpenFile = async () => {
    setShowDropdown(false);
    try {
      const p = activePane?.path || '';
      const startFolder = p.startsWith('/') ? (p.slice(0, p.lastIndexOf('/')) || '/') : undefined;
      const picked = await bridge.openFileDialog({ directory: false, currentFolder: startFolder });
      if (picked) storeActions.openFileByPath(picked);
    } catch (e) {
      console.warn('Open file error:', e);
    }
  };

  const handleOpenFolder = async () => {
    setShowDropdown(false);
    try {
      const picked = await bridge.openFileDialog({ directory: true, currentFolder: store.projectPath });
      if (picked) {
        setStore({ projectPath: picked });
        storeActions.navigateTo(picked);
      }
    } catch (e) {
      console.warn('Open folder error:', e);
    }
  };

  const handleSaveActive = async () => {
    setShowDropdown(false);
    if (store.activePaneId) {
      await storeActions.saveFile(store.activePaneId);
    }
  };

  const handleSaveAsActive = async () => {
    setShowDropdown(false);
    if (store.activePaneId) {
      await storeActions.saveFileAs(store.activePaneId);
    }
  };

  const activePane = store.panes.find(p => p.id === store.activePaneId);

  return (
    <header className="app-top-header">
      {/* Left controls: Sidebar toggle & File dropdown menu */}
      <div className="header-left">
        <button
          type="button"
          onClick={() => storeActions.toggleSidebar()}
          className={`header-icon-btn ${store.sidebarVisible ? 'active' : ''}`}
          data-tip="Toggle explorer panel"
        >
          <Menu size={15} />
        </button>

        <div className="relative-wrap" ref={dropdownRef}>
          <button
            type="button"
            onClick={() => setShowDropdown(!showDropdown)}
            className={`header-menu-toggle-btn ${showDropdown ? 'active' : ''}`}
            data-tip="File menu"
          >
            <span>File</span>
            <ChevronDown size={11} className={showDropdown ? 'rotate-180' : ''} />
          </button>

          {showDropdown && (
            <div className="header-dropdown-menu animate-fade-in">
              <button type="button" className="dropdown-item" onClick={handleNewFile}>
                <FilePlus size={13} color="var(--accent-cyan)" />
                <span>New File</span>
                <span className="dropdown-shortcut">Ctrl+N</span>
              </button>
              <button type="button" className="dropdown-item" onClick={handleOpenFile}>
                <FolderOpen size={13} color="var(--accent-cyan)" />
                <span>Open File...</span>
                <span className="dropdown-shortcut">Ctrl+O</span>
              </button>
              <button type="button" className="dropdown-item" onClick={handleOpenFolder}>
                <FolderSearch size={13} color="var(--accent-yellow)" />
                <span>Open Project Folder...</span>
              </button>
              <button
                type="button"
                className="dropdown-item"
                onClick={() => {
                  setShowDropdown(false);
                  storeActions.openPreview('', 'Web Preview');
                }}
              >
                <Globe size={13} color="var(--accent-cyan)" />
                <span>Web Preview</span>
              </button>
              <div className="dropdown-divider" />
              <button
                type="button"
                className="dropdown-item"
                onClick={handleSaveActive}
                disabled={!activePane?.isUnsaved}
              >
                <Save size={13} color={activePane?.isUnsaved ? 'var(--accent-green)' : 'var(--text-muted)'} />
                <span>Save Current</span>
                <span className="dropdown-shortcut">Ctrl+S</span>
              </button>
              <button
                type="button"
                className="dropdown-item"
                onClick={handleSaveAsActive}
                disabled={!activePane}
              >
                <Save size={13} color={activePane ? 'var(--accent-green)' : 'var(--text-muted)'} />
                <span>Save As…</span>
                <span className="dropdown-shortcut">Ctrl+Shift+S</span>
              </button>
            </div>
          )}
        </div>

        {/* Profile toggle — temporarily hidden until GitHub OAuth app is registered.
            Re-enable by removing the display:'none' wrapper div below. */}
        <div style={{ display: 'none' }}>
          <button
            type="button"
            onClick={() => setStore({ profileOpen: !store.profileOpen })}
            className="header-profile-btn"
            data-tip="User profile & GitHub integration"
            style={{
              width: '24px',
              height: '24px',
              borderRadius: '50%',
              background: 'var(--matugen-primary, #a0c9dc)',
              color: 'var(--matugen-on-secondary, #1d343c)',
              display: 'flex',
              alignItems: 'center',
              justifyContent: 'center',
              border: 'none',
              cursor: 'pointer',
              padding: 0,
              flexShrink: 0,
              marginLeft: '2px',
              boxShadow: store.profileOpen ? '0 0 8px var(--matugen-primary, #a0c9dc)' : 'none',
              transition: 'all 0.15s ease',
            }}
          >
            <User size={13} color="var(--matugen-on-secondary, #1d343c)" />
          </button>
        </div>
      </div>

      {/* Center: Open Pane Tabs */}
      <div className="header-center-tabs" ref={tabsContainerRef} onWheel={handleWheelTabs} style={{ userSelect: 'none', WebkitUserSelect: 'none' }}>
        {store.panes.map(pane => {
          const isActive = pane.id === store.activePaneId;
          return (
            <div
              key={pane.id}
              ref={(el) => { tabRefs.current[pane.id] = el; }}
              className={`header-tab ${isActive ? 'active' : ''} ${dragOverId === pane.id ? 'tab-drag-over' : ''} ${draggedId === pane.id ? 'tab-dragging' : ''}`}
              style={{ userSelect: 'none', WebkitUserSelect: 'none' }}
              onClick={() => { if (!suppressClickRef.current) storeActions.setActivePane(pane.id); }}
              data-tip={pane.path || pane.name}
              onContextMenu={(e) => {
                // Suppress the Qt WebEngine native menu and show our own.
                e.preventDefault();
                e.stopPropagation();
                storeActions.setActivePane(pane.id);
                setTabMenu({ x: e.clientX, y: e.clientY, paneId: pane.id });
              }}
              onPointerDown={(e) => {
                // Manual pointer-based reordering instead of native HTML5
                // drag-and-drop: the native DnD API depends on platform
                // integration that embedded WebKitGTK views don't reliably
                // provide (drag sessions can get stuck with no drop ever
                // firing). Plain pointer events work the same everywhere.
                if (e.button !== 0) return;
                window.getSelection()?.removeAllRanges();
                pointerStartRef.current = { x: e.clientX, y: e.clientY, id: pane.id };
              }}
            >
              {getTabIcon(pane)}
              {pane.isReadOnly && (
                <button
                  type="button"
                  className="tab-readonly-badge"
                  data-tip="Read-only · Click to unlock with superuser password"
                  onClick={(e) => {
                    e.stopPropagation();
                    if (pane.path) storeActions.openPasswordPrompt(pane.path, undefined, 'file', 'canvas');
                  }}
                >
                  <Lock size={10} />
                </button>
              )}
              {pane.isUnsaved && <span className="tab-unsaved-dot" data-tip="Unsaved changes" />}
              {pane.externalChanged && (
                <button
                  type="button"
                  className="tab-external-badge"
                  data-tip="Changed on disk - click to reload"
                  onClick={(e) => { e.stopPropagation(); void storeActions.reloadPaneFromDisk(pane.id); }}
                >!</button>
              )}
              <span className="tab-title">{pane.name}</span>
              {fileStatusClass(pane.path, store.gitStatus, store.errorFiles) && (
                <span
                  className={`tab-status-badge ${fileStatusClass(pane.path, store.gitStatus, store.errorFiles)}`}
                  data-tip={fileStatusLetter(pane.path, store.gitStatus, store.errorFiles) === '!' ? 'Syntax error' : `Git: ${store.gitStatus[pane.path!]}`}
                >
                  {fileStatusLetter(pane.path, store.gitStatus, store.errorFiles)}
                </span>
              )}
              <button
                type="button"
                className="tab-close-btn"
                onClick={(e) => {
                  e.stopPropagation();
                  storeActions.closePane(pane.id);
                }}
                data-tip="Close tab"
              >
                <X size={11} />
              </button>
            </div>
          );
        })}
      </div>

      {/* Right controls: Agent State Chip, Chat Toggle */}
      <div className="header-right">
        {/* Agent state chip — launches ModelManager popup */}
        {(() => {
          const hasAgent = hasActiveAgentConfig(store);
          // Provider chosen but no valid model (e.g. the active Ollama model was
          // deleted) -> prompt to select a model; nothing configured -> select an agent.
          const agentStateLabel = store.agentRunning
            ? 'Agent busy'
            : hasAgent
              ? 'Agent idle'
              : isAgentProviderActive(store)
                ? 'Select a model'
                : 'Select an agent';
          return (
            <button
              type="button"
              className={`model-chip agent-state-chip ${store.agentRunning ? 'busy' : hasAgent ? 'idle' : 'none'}`}
              onClick={() => setStore({ modelManagerOpen: true })}
              data-tip="Configure inference backend"
            >
              <div
                className={`status-dot ${store.agentRunning ? 'busy' : hasAgent ? 'ready' : 'idle'}`}
                style={
                  store.agentRunning
                    ? {
                        background: 'var(--matugen-surface-tint, #a0c9dc)',
                        boxShadow: '0 0 8px var(--matugen-primary, #a0c9dc)',
                        animation: 'pulse 1.2s ease-in-out infinite',
                      }
                    : hasAgent
                      ? {
                          background: 'var(--matugen-primary, #a0c9dc)',
                          boxShadow: '0 0 6px var(--matugen-primary, #a0c9dc)',
                        }
                      : { background: 'var(--text-muted)' }
                }
              />
              <Cpu
                size={12}
                style={{
                  color: store.agentRunning || hasAgent ? 'var(--matugen-primary, #a0c9dc)' : 'var(--text-muted)',
                  transition: 'color var(--transition-fast)',
                }}
              />
              <span className={store.agentRunning ? 'agent-state-busy-text' : hasAgent ? 'agent-state-text-idle' : 'agent-state-text-none'}>
                {agentStateLabel}
              </span>
            </button>
          );
        })()}

        <button
          type="button"
          onClick={() => setStore({ memoryPanelOpen: true })}
          className="header-icon-btn"
          data-tip="Agent memories"
        >
          <BookOpen size={15} />
        </button>

        <button
          type="button"
          onClick={() => storeActions.toggleTerminal()}
          className={`header-icon-btn ${store.terminalVisible ? 'active' : ''}`}
          data-tip="Toggle terminal (Ctrl+3)"
        >
          <TerminalSquare size={15} />
        </button>

        <button
          type="button"
          onClick={() => storeActions.toggleChat()}
          className={`header-icon-btn ${store.chatVisible ? 'active' : ''}`}
          data-tip="Toggle chat panel"
        >
          <MessageSquare size={15} />
        </button>
      </div>

      {tabMenu && createPortal(
        (() => {
          const idx = store.panes.findIndex(p => p.id === tabMenu.paneId);
          const pane = idx >= 0 ? store.panes[idx] : null;
          if (!pane) return null;
          const hasRight = idx < store.panes.length - 1;
          const hasOthers = store.panes.length > 1;
          const anySaved = store.panes.some(p => !p.isUnsaved);
          const inContext = pane.path && (
            store.contextFiles.some(f => f.path === pane.path) ||
            store.contextImages.some(i => i.path === pane.path)
          );
          // Keep the menu inside the viewport.
          const left = Math.min(tabMenu.x, window.innerWidth - 210);
          const top = Math.min(tabMenu.y, window.innerHeight - 280);
          return (
            <div
              className="agent-context-menu tab-context-menu"
              style={{ left, top }}
              onPointerDown={(e) => e.stopPropagation()}
              onContextMenu={(e) => e.preventDefault()}
            >
              <button onClick={() => runTabAction('close')}><X size={13} /> Close<span className="menu-accel">Ctrl+W</span></button>
              <button disabled={!hasOthers} onClick={() => runTabAction('close-others')}><Files size={13} /> Close Others</button>
              <button disabled={!hasRight} onClick={() => runTabAction('close-right')}><ArrowRight size={13} /> Close to the Right</button>
              <button disabled={!anySaved} onClick={() => runTabAction('close-saved')}><Check size={13} /> Close Saved</button>
              <button onClick={() => runTabAction('close-all')}><X size={13} /> Close All</button>
              <div className="menu-separator" />
              <button onClick={() => runTabAction('undo')}><Undo2 size={13} /> Undo<span className="menu-accel">Ctrl+Z</span></button>
              <button onClick={() => runTabAction('redo')}><Redo2 size={13} /> Redo<span className="menu-accel">Ctrl+Shift+Z</span></button>
              <div className="menu-separator" />
              <button onClick={() => runTabAction('save')}><Save size={13} /> Save<span className="menu-accel">Ctrl+S</span></button>
              <button onClick={() => runTabAction('save-as')}><Save size={13} /> Save As<span className="menu-accel">Ctrl+Shift+S</span></button>
              <button disabled={!pane.path} onClick={() => runTabAction('rename')}><PenLine size={13} /> Rename…</button>
              <button disabled={!pane.path} onClick={() => runTabAction('toggle-context')}>
                <FileText size={13} /> {inContext ? 'Remove from Context' : 'Add to Context'}
              </button>
              <div className="menu-separator" />
              <button disabled={!pane.path} onClick={() => runTabAction('copy-path')}><Copy size={13} /> Copy Path<span className="menu-accel">Ctrl+Alt+C</span></button>
              <button disabled={!pane.path} onClick={() => runTabAction('copy-relative')}><Copy size={13} /> Copy Relative Path</button>
            </div>
          );
        })(),
        document.body,
      )}
      <RenameDialog
        open={renamePane !== null}
        initialName={renamePane?.name ?? ''}
        onCancel={() => setRenamePane(null)}
        onSubmit={(newName) => {
          const p = renamePane;
          setRenamePane(null);
          if (!p?.path) return;
          const parent = p.path.slice(0, p.path.lastIndexOf('/'));
          const newPath = `${parent}/${newName}`;
          if (newPath !== p.path) void storeActions.renamePath(p.path, newPath);
        }}
      />
    </header>
  );
};
