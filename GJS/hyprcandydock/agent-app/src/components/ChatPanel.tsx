import React, { useState, useRef, useEffect } from 'react';
import { createPortal } from 'react-dom';
import {
  MessageSquare,
  ChevronDown,
  Plus,
  Trash2,
  X,
  Pencil,
  Check,
  Sparkles,
  KeyRound,
} from 'lucide-react';
import { useStore, storeActions, setStore, hasAgentsAccess } from '../store';
import { FileIcon } from '../utils/fileIcons';
import { ChatStream } from './ChatStream';
import { Composer } from './Composer';
import { ImageLightboxModal } from './ImageLightboxModal';
import { getMediaUrl } from '../utils/media';
import { bridge } from '../bridge';

const GUMROAD_CHECKOUT_URL = 'https://mirukai.gumroad.com/l/HyprCandy-Workspace';

function relativeTime(ts: number) {
  const diff = Date.now() - ts;
  if (diff < 60_000) return 'just now';
  if (diff < 3600_000) return Math.floor(diff / 60_000) + 'm ago';
  if (diff < 86400_000) return Math.floor(diff / 3600_000) + 'h ago';
  return Math.floor(diff / 86400_000) + 'd ago';
}

/**
 * Friendly Gumroad membership gate shown in place of the chat stream + composer
 * until an Agents license is validated. Agentic chat needs the membership; free
 * inline completions (Monaco ghost text) are ungated and live on the model
 * manager's Completions tab, so we point locked users there too.
 */
const LockedGate: React.FC = () => {
  const PRIMARY = 'var(--matugen-primary, #a0c9dc)';
  const ON_PRIMARY = 'var(--matugen-on-secondary, #1d343c)';
  return (
    <div
      style={{
        flex: 1, minHeight: 0, overflowY: 'auto',
        display: 'flex', flexDirection: 'column', alignItems: 'center', justifyContent: 'center',
        gap: '14px', padding: '28px 24px', textAlign: 'center',
      }}
    >
      <div
        style={{
          width: 52, height: 52, borderRadius: 'var(--radius-lg, 14px)', background: PRIMARY,
          display: 'flex', alignItems: 'center', justifyContent: 'center',
          boxShadow: '0 8px 24px rgba(0,0,0,.35)',
        }}
      >
        <Sparkles size={26} color={ON_PRIMARY} />
      </div>

      <div style={{ fontSize: '15px', fontWeight: 700, color: 'var(--text-primary)' }}>
        HyprCandy Agents
      </div>

      <p style={{ fontSize: '12.5px', lineHeight: 1.55, color: 'var(--text-muted)', maxWidth: '320px', margin: 0 }}>
        Your 2-week free trial has ended. Cloud (OpenRouter) agentic chat needs a
        HyprCandy Workspace membership ($2/mo, UI-only; you never pay extra on
        tokens). Local Ollama agents and free inline completions stay unlocked —
        switch to the <strong>Local (Ollama)</strong> backend in the model manager.
      </p>

      <div style={{ display: 'flex', flexDirection: 'column', gap: '8px', width: '100%', maxWidth: '260px', marginTop: '4px' }}>
        <button
          type="button"
          onClick={() => bridge.openExternalUrl(GUMROAD_CHECKOUT_URL)}
          style={{
            padding: '9px 14px', borderRadius: '9999px', border: 'none', cursor: 'pointer',
            background: PRIMARY, color: ON_PRIMARY, fontSize: '12.5px', fontWeight: 700,
            letterSpacing: '.01em',
          }}
        >
          Subscribe ($2/mo)
        </button>
        <button
          type="button"
          onClick={() => setStore({ modelManagerTab: 'agents', modelManagerOpen: true })}
          style={{
            display: 'inline-flex', alignItems: 'center', justifyContent: 'center', gap: '6px',
            padding: '8px 14px', borderRadius: '9999px', cursor: 'pointer',
            background: 'transparent', color: PRIMARY, border: `1px solid ${PRIMARY}`,
            fontSize: '12px', fontWeight: 700,
          }}
        >
          <KeyRound size={13} />
          <span>Enter license key</span>
        </button>
      </div>
    </div>
  );
};

export const ChatPanel: React.FC = () => {
  const [store] = useStore();
  const panelRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!store.chatVisible) {
      const ae = document.activeElement as HTMLElement | null;
      if (ae && (panelRef.current?.contains(ae) || ae.tagName === 'TEXTAREA' || ae.tagName === 'INPUT')) {
        ae.blur();
      }
    }
  }, [store.chatVisible]);

  const [renamingId, setRenamingId] = useState<string | null>(null);
  const [renameValue, setRenameValue] = useState('');

  const startRename = (e: React.MouseEvent, id: string, currentTitle: string) => {
    e.stopPropagation();
    setRenamingId(id);
    setRenameValue(currentTitle);
  };
  const commitRename = (id: string) => {
    storeActions.renameSession(id, renameValue);
    setRenamingId(null);
  };
  const [showSessionsDropdown, setShowSessionsDropdown] = useState(false);
  const [hoveredImage, setHoveredImage] = useState<string | null>(null);
  const dropdownRef = useRef<HTMLDivElement>(null);

  // Resize handling
  const isResizing = useRef(false);
  const startX = useRef(0);
  const startWidth = useRef(0);

  const startResize = (e: React.MouseEvent) => {
    e.preventDefault();
    isResizing.current = true;
    startX.current = e.clientX;
    startWidth.current = store.chatWidth;

    const onMouseMove = (moveEvent: MouseEvent) => {
      if (!isResizing.current) return;
      // Dragging left handle: moving left increases width
      const delta = startX.current - moveEvent.clientX;
      const newWidth = Math.max(260, Math.min(window.innerWidth * 0.7, startWidth.current + delta));
      storeActions.setChatWidth(newWidth);
    };

    const onMouseUp = () => {
      isResizing.current = false;
      window.removeEventListener('mousemove', onMouseMove);
      window.removeEventListener('mouseup', onMouseUp);
    };

    window.addEventListener('mousemove', onMouseMove);
    window.addEventListener('mouseup', onMouseUp);
  };

  // Close session dropdown when clicking outside
  useEffect(() => {
    const handleClickOutside = (event: MouseEvent) => {
      if (dropdownRef.current && !dropdownRef.current.contains(event.target as Node)) {
        setShowSessionsDropdown(false);
      }
    };
    if (showSessionsDropdown) {
      document.addEventListener('mousedown', handleClickOutside);
    }
    return () => document.removeEventListener('mousedown', handleClickOutside);
  }, [showSessionsDropdown]);

  const activeSession = store.sessions.find(s => s.id === store.activeSessionId);
  const imageSource = (image: { path: string; data: string }) => {
    if (image.data?.startsWith('data:') || image.data?.startsWith('http:') || image.data?.startsWith('https:')) return image.data;
    if (image.data?.startsWith('file://')) return getMediaUrl(image.data.slice('file://'.length));
    // Only use path as a media URL if it looks like an absolute file path
    if (image.path?.startsWith('/')) return getMediaUrl(image.path);
    return '';
  };
  /** Returns true only when imageSource would yield a loadable URL */
  const hasValidImageSrc = (image: { path: string; data: string }) => {
    const src = imageSource(image);
    return !!src;
  };

  return (
    <div className="chat-panel-inner" ref={panelRef} onContextMenu={(e) => e.preventDefault()}>
      {/* Left resize handle */}
      <div className="resize-handle resize-handle-left" onMouseDown={startResize} />

      {/* Header: sessions dropdown (left) + clear button (right) */}
      <div className="chat-panel-header">
        <div className="chat-header-actions" style={{ flex: 1 }}>
          {/* Sessions Dropdown Popup */}
          <div className="relative-wrap" ref={dropdownRef}>
            <button
              type="button"
              className={`chat-header-btn ${showSessionsDropdown ? 'active' : ''}`}
              onClick={() => setShowSessionsDropdown(!showSessionsDropdown)}
              title="Switch or create quest"
            >
              <span className="chat-session-btn-title">
                {activeSession?.title || 'Quests'}
              </span>
              <ChevronDown size={12} className={showSessionsDropdown ? 'rotate-180' : ''} />
            </button>

            {showSessionsDropdown && (
              <div className="chat-sessions-dropdown-popup animate-fade-in">
                <button
                  type="button"
                  className="dropdown-new-chat-btn"
                  onClick={() => {
                    storeActions.createSession();
                    setShowSessionsDropdown(false);
                  }}
                >
                  <Plus size={13} color="var(--accent-cyan)" />
                  <span>New Quest</span>
                </button>

                <div className="dropdown-quests-label">Quests</div>
                <div className="dropdown-sessions-list">
                  {[...store.sessions].sort((a, b) => b.updatedAt - a.updatedAt).map(s => (
                    <div
                      key={s.id}
                      className={`dropdown-session-item ${s.id === store.activeSessionId ? 'active' : ''}`}
                      onClick={() => {
                        if (renamingId === s.id) return;
                        storeActions.switchSession(s.id);
                        setShowSessionsDropdown(false);
                      }}
                      onDoubleClick={(e) => { if (renamingId !== s.id) startRename(e, s.id, s.title); }}
                    >
                      <MessageSquare size={12} className="session-icon" />
                      {renamingId === s.id ? (
                        <input
                          autoFocus
                          className="session-rename-input"
                          value={renameValue}
                          onClick={(e) => e.stopPropagation()}
                          onChange={(e) => setRenameValue(e.target.value)}
                          onKeyDown={(e) => {
                            if (e.key === 'Enter') commitRename(s.id);
                            if (e.key === 'Escape') setRenamingId(null);
                          }}
                          onBlur={() => commitRename(s.id)}
                        />
                      ) : (
                        <div className="session-item-text">
                          <div className="session-item-name">{s.title}</div>
                          <div className="session-item-time">{relativeTime(s.updatedAt)}</div>
                        </div>
                      )}
                      {renamingId === s.id ? (
                        <button
                          type="button"
                          className="session-delete-btn"
                          onClick={(e) => { e.stopPropagation(); commitRename(s.id); }}
                          title="Save name"
                        >
                          <Check size={12} />
                        </button>
                      ) : (
                        <button
                          type="button"
                          className="session-delete-btn"
                          onClick={(e) => startRename(e, s.id, s.title)}
                          title="Rename quest"
                        >
                          <Pencil size={12} />
                        </button>
                      )}
                      <button
                        type="button"
                        className="session-delete-btn"
                        onClick={(e) => {
                          e.stopPropagation();
                          storeActions.deleteSession(s.id);
                        }}
                        title="Delete quest"
                      >
                        <X size={12} />
                      </button>
                    </div>
                  ))}
                </div>
              </div>
            )}
          </div>
        </div>

        {/* Clear button — far right */}
        <button
          type="button"
          className="chat-header-btn"
          onClick={() => storeActions.clearCurrentMessages()}
          title="Clear conversation"
          style={{ marginLeft: 'auto', flexShrink: 0 }}
        >
          <Trash2 size={13} />
        </button>

      </div>

      {/* Locked: trial expired & no validated Agents license AND the chat is
          pointed at a cloud/OpenRouter backend. Local Ollama agents run straight
          from the machine, so they are intentionally NOT gated — the Gumroad
          membership applies only to the Agents tab's Cloud (OpenRouter) backend. */}
      {!hasAgentsAccess(store) && store.activeBackendCategory !== 'local' && store.byokProvider !== 'ollama' ? (
        <LockedGate />
      ) : (
        <>
      {/* Minimal ambient gradient line — a subtle "the agent is thinking"
          signal distinct from the text-based activity timeline. */}
      {store.agentRunning && <div className="agent-thinking-line" />}

      {/* Chat Messages Stream */}
      <div className="chat-panel-stream-wrap">
        <ChatStream />
      </div>

      {/* The project tree is implicit context; these are explicit additions. */}
      {(store.contextFiles.length > 0 || store.contextImages.length > 0) && <div className="chat-context-chips-bar">
          <span className="context-chips-label">CONTEXT</span>
          {store.contextFiles.map(cf => (
            <span
              key={cf.path}
              className="context-chip clickable"
              onClick={() => storeActions.openFileByPath(cf.path)}
              title={`Open ${cf.name} in canvas`}
              style={{ cursor: 'pointer' }}
            >
              <FileIcon name={cf.name} size={11} />
              <span className="context-chip-name">{cf.name}</span>
              <button
                type="button"
                className="context-chip-remove"
                onClick={(e) => {
                  e.stopPropagation();
                  storeActions.removeContextFile(cf.path);
                }}
                title="Remove from context"
              >
                <X size={10} />
              </button>
            </span>
          ))}
          {store.contextImages.filter(ci => !!(ci.data || ci.path)).map(ci => (
            <span key={ci.path} className="context-chip context-image-chip" onClick={() => setHoveredImage(imageSource(ci))} style={{ cursor: 'pointer' }}>
              <span
                className="context-image-hover-target"
                title="Click to view full image in lightbox"
                style={{ display: 'flex', alignItems: 'center' }}
              >
                {hasValidImageSrc(ci) && (
                  <img
                    src={imageSource(ci)}
                    alt={ci.path.split('/').pop() || 'Context image'}
                    className="context-image-thumb"
                    onError={(e) => {
                      const el = e.currentTarget as HTMLImageElement;
                      el.style.display = 'none';
                      // Also hide the parent hover-target span to avoid phantom spacing
                      const parent = el.parentElement as HTMLElement | null;
                      if (parent) parent.style.display = 'none';
                    }}
                  />
                )}
              </span>
              <span
                className="context-chip-name"
                title={`Click to view ${ci.path.split('/').pop()} in lightbox`}
              >
                {ci.path.split('/').pop()}
              </span>
              <button
                type="button"
                className="context-chip-remove"
                onClick={(e) => { e.stopPropagation(); setHoveredImage(null); storeActions.removeContextImage(ci.path); }}
                title="Remove from context"
              >
                <X size={10} />
              </button>
            </span>
          ))}
      </div>}
      {hoveredImage && (
        <ImageLightboxModal
          src={hoveredImage}
          onClose={() => setHoveredImage(null)}
        />
      )}

      {/* Composer at bottom */}
      <Composer />
        </>
      )}
    </div>
  );
};
