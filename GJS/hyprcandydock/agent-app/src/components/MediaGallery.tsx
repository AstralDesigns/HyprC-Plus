import React, { useState, useRef, useEffect } from 'react';
import { createPortal } from 'react-dom';
import { Image as ImageIcon, Video, Plus, Check, Copy, Move, Clipboard, PenLine, Trash2 } from 'lucide-react';
import { useStore, storeActions, FileSystemItem } from '../store';
import { bridge } from '../bridge';
import { RenameDialog } from './RenameDialog';
import { getMediaUrl } from '../utils/media';

interface MediaGalleryProps {
  mediaItems: FileSystemItem[];
  mediaType: 'image' | 'video';
}

export const MediaGallery: React.FC<MediaGalleryProps> = ({ mediaItems, mediaType }) => {
  const [store] = useStore();
  const [lightboxIndex, setLightboxIndex] = useState<number | null>(null);
  const wheelTimeoutRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  const openLightbox = (index: number) => {
    setLightboxIndex(index);
  };

  const closeLightbox = () => {
    setLightboxIndex(null);
  };

  const navigateLightbox = (direction: 'prev' | 'next') => {
    if (lightboxIndex === null) return;
    if (direction === 'prev') {
      const newIndex = lightboxIndex > 0 ? lightboxIndex - 1 : mediaItems.length - 1;
      setLightboxIndex(newIndex);
    } else {
      const newIndex = lightboxIndex < mediaItems.length - 1 ? lightboxIndex + 1 : 0;
      setLightboxIndex(newIndex);
    }
  };

  // Keyboard navigation when lightbox is active
  useEffect(() => {
    if (lightboxIndex === null) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') closeLightbox();
      else if (e.key === 'ArrowLeft') navigateLightbox('prev');
      else if (e.key === 'ArrowRight') navigateLightbox('next');
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [lightboxIndex, mediaItems.length]);

  const isInContext = (path: string): boolean => {
    return store.contextImages.some(img => img.path === path);
  };

  const toggleContext = (e: React.MouseEvent, item: FileSystemItem) => {
    e.preventDefault();
    e.stopPropagation();
    if (mediaType !== 'image') return;
    if (isInContext(item.path)) {
      storeActions.removeContextImage(item.path);
    } else {
      storeActions.addContextImage({ path: item.path, data: getMediaUrl(item.path) });
    }
  };

  const currentItem = lightboxIndex !== null ? mediaItems[lightboxIndex] : null;

  // ── Thumbnail context menu (same actions as the Sidebar tree) ──────────
  const [menu, setMenu] = useState<{ x: number; y: number; item: FileSystemItem } | null>(null);
  const [pendingDelete, setPendingDelete] = useState<FileSystemItem | null>(null);
  const [pendingRename, setPendingRename] = useState<FileSystemItem | null>(null);

  const dirOf = (p: string) => p.slice(0, p.lastIndexOf('/')) || '/';
  const shellQuote = (value: string) => `'${value.replace(/'/g, `'\\''`)}'`;

  // Close the tile menu on outside press, blur or Escape (mirrors the Sidebar).
  useEffect(() => {
    if (!menu) return;
    const close = () => setMenu(null);
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') close(); };
    window.addEventListener('pointerdown', close);
    window.addEventListener('blur', close);
    window.addEventListener('keydown', onKey);
    return () => {
      window.removeEventListener('pointerdown', close);
      window.removeEventListener('blur', close);
      window.removeEventListener('keydown', onKey);
    };
  }, [menu]);

  // Tiles are a snapshot taken when the tab opened, so re-scan the folder after
  // every mutation and keep the sidebar tree in step with it.
  const afterMutation = async (dir: string) => {
    await storeActions.refreshMediaGalleries(dir);
    storeActions.refreshDirectory();
  };

  const runMediaAction = async (action: 'copy' | 'move' | 'delete' | 'rename' | 'copy-path') => {
    const entry = menu?.item;
    setMenu(null);
    if (!entry) return;
    if (action === 'copy-path') { void bridge.copyToClipboard(entry.path); return; }
    if (action === 'delete') { setPendingDelete(entry); return; }
    if (action === 'rename') { setPendingRename(entry); return; }
    if (action === 'copy' || action === 'move') {
      const dir = dirOf(entry.path);
      const destination = await bridge.openFileDialog({ directory: true, currentFolder: dir });
      if (!destination) return;
      await bridge.execCommand(`${action === 'copy' ? 'cp -R' : 'mv'} ${shellQuote(entry.path)} ${shellQuote(destination)}`, dir);
      await afterMutation(dir);
    }
  };

  const confirmDelete = async () => {
    const entry = pendingDelete;
    setPendingDelete(null);
    if (!entry) return;
    const dir = dirOf(entry.path);
    await bridge.execCommand(`rm -rf -- ${shellQuote(entry.path)}`, dir);
    await afterMutation(dir);
  };

  // Rename in place: swap only the leaf name under the current parent, then
  // re-scan (renamePath already re-points the tab and any open panes).
  const confirmRename = async (newName: string) => {
    const entry = pendingRename;
    setPendingRename(null);
    if (!entry || !newName) return;
    const dir = dirOf(entry.path);
    const newPath = `${dir === '/' ? '' : dir}/${newName}`;
    if (newPath === entry.path) return;
    await storeActions.renamePath(entry.path, newPath);
    await afterMutation(dir);
  };

  // Escape cancels, Enter accepts the delete prompt -- window capture because the
  // dialog is portalled into document.body, and to keep the keys from reaching the
  // lightbox navigation handler underneath.
  useEffect(() => {
    if (!pendingDelete) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        setPendingDelete(null);
      } else if (e.key === 'Enter') {
        e.preventDefault();
        e.stopPropagation();
        void confirmDelete();
      }
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pendingDelete]);

  // A delete shortens the tile list; if the open lightbox now points past its
  // end, close it rather than showing whatever neighbour shifted into the index.
  useEffect(() => {
    if (lightboxIndex !== null && lightboxIndex >= mediaItems.length) setLightboxIndex(null);
  }, [lightboxIndex, mediaItems.length]);

  return (
    <div className="media-gallery-container">
      <div className="media-gallery-grid">
        {mediaItems.length === 0 && (
          <div className="media-gallery-empty">
            No {mediaType === 'image' ? 'images' : 'videos'} left in this folder.
          </div>
        )}
        {mediaItems.map((item, index) => {
          const inContext = mediaType === 'image' ? isInContext(item.path) : false;
          return (
            <div
              key={item.path}
              className="media-card group"
              onClick={() => openLightbox(index)}
              onContextMenu={(e) => {
                e.preventDefault();
                setMenu({ x: e.clientX, y: e.clientY, item });
              }}
              title={item.name}
            >
              {mediaType === 'image' ? (
                <img
                  src={getMediaUrl(item.path)}
                  alt={item.name}
                  className="media-thumb"
                  loading="lazy"
                  onError={(e) => {
                    (e.target as HTMLImageElement).src = 'data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100"><rect width="100" height="100" fill="%231a232a"/><text x="50" y="50" text-anchor="middle" fill="%238da8b5" font-size="12">Image</text></svg>';
                  }}
                />
              ) : (
                <video
                  src={`${getMediaUrl(item.path)}#t=0.001`}
                  className="media-thumb"
                  preload="metadata"
                  muted
                  playsInline
                />
              )}

              <div className="media-card-overlay">
                {mediaType === 'image' && (
                  <div className="media-card-actions">
                    <button
                      type="button"
                      onClick={(e) => toggleContext(e, item)}
                      className={`context-badge-btn ${inContext ? 'active' : ''}`}
                      title={inContext ? 'Remove from agent context' : 'Add to agent context'}
                    >
                      {inContext ? <Check size={12} /> : <Plus size={12} />}
                      <span>{inContext ? 'In Context' : 'Context'}</span>
                    </button>
                  </div>
                )}
                <div className="media-card-footer">
                  <span className="media-card-name">{item.name}</span>
                </div>
              </div>
            </div>
          );
        })}
      </div>

      {lightboxIndex !== null && currentItem && (
        <div className="media-lightbox-overlay" onClick={closeLightbox}>
          {mediaItems.length > 1 && (
            <>
              <button
                type="button"
                className="lightbox-nav-btn prev"
                onClick={(e) => {
                  e.stopPropagation();
                  navigateLightbox('prev');
                }}
                title="Previous"
              >
                ‹
              </button>
              <button
                type="button"
                className="lightbox-nav-btn next"
                onClick={(e) => {
                  e.stopPropagation();
                  navigateLightbox('next');
                }}
                title="Next"
              >
                ›
              </button>
            </>
          )}

          <div className="lightbox-content" onClick={(e) => e.stopPropagation()}>
            {mediaType === 'image' ? (
              <img
                src={getMediaUrl(currentItem.path)}
                alt={currentItem.name}
                className="lightbox-media"
              />
            ) : (
              <video
                src={getMediaUrl(currentItem.path)}
                controls
                autoPlay
                playsInline
                className="lightbox-media"
              />
            )}
          </div>

          <div className="lightbox-caption">
            <span>{lightboxIndex + 1} / {mediaItems.length} — {currentItem.name}</span>
            {mediaType === 'image' && (
              <button
                type="button"
                className={`caption-context-btn ${isInContext(currentItem.path) ? 'active' : ''}`}
                onClick={(e) => toggleContext(e, currentItem)}
              >
                {isInContext(currentItem.path) ? 'In Agent Context' : '+ Add to Agent Context'}
              </button>
            )}
          </div>
        </div>
      )}
      {menu && createPortal(
        (() => {
          const flipUp = menu.y + 190 > window.innerHeight;
          const posStyle: React.CSSProperties = {
            left: Math.min(menu.x, Math.max(8, window.innerWidth - 180)),
            ...(flipUp
              ? { bottom: Math.max(8, window.innerHeight - menu.y) }
              : { top: Math.max(8, menu.y) }),
          };
          return (
            <div
              className="agent-context-menu tab-context-menu"
              style={posStyle}
              onPointerDown={(event) => event.stopPropagation()}
              onContextMenu={(event) => event.preventDefault()}
            >
              <button onClick={() => void runMediaAction('copy')}><Copy size={12} /> Copy to...</button>
              <button onClick={() => void runMediaAction('move')}><Move size={12} /> Move to...</button>
              <button onClick={() => void runMediaAction('copy-path')}><Clipboard size={12} /> Copy path</button>
              <div className="menu-separator" />
              <button onClick={() => void runMediaAction('rename')}><PenLine size={12} /> Rename</button>
              <button className="danger" onClick={() => void runMediaAction('delete')}><Trash2 size={12} /> Delete</button>
            </div>
          );
        })(),
        document.body,
      )}
      {pendingDelete && createPortal(
        <div className="agent-dialog-overlay" onPointerDown={() => setPendingDelete(null)}>
          <div className="agent-dialog" onPointerDown={(event) => event.stopPropagation()}>
            <div className="agent-dialog-title">Delete file?</div>
            <div className="agent-dialog-body">
              <span className="agent-dialog-name">{pendingDelete.name}</span>
              <span className="agent-dialog-hint">This removes it from disk. This can't be undone.</span>
            </div>
            <div className="agent-dialog-actions">
              <button type="button" className="agent-dialog-btn" onClick={() => setPendingDelete(null)}>Cancel</button>
              <button type="button" autoFocus className="agent-dialog-btn danger" onClick={() => void confirmDelete()}>Delete</button>
            </div>
          </div>
        </div>,
        document.body,
      )}
      <RenameDialog
        open={pendingRename !== null}
        initialName={pendingRename?.name ?? ''}
        title="Rename file"
        onCancel={() => setPendingRename(null)}
        onSubmit={(newName) => void confirmRename(newName)}
      />
    </div>
  );
};
