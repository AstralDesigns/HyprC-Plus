import React from 'react';
import { createPortal } from 'react-dom';
import { FolderSymlink, FileWarning } from 'lucide-react';
import type { CopyMoveConflict } from '../utils/fileOps';

// ═══════════════════════════════════════════════════════════════════════════
//  ConflictConfirmDialog.tsx — the "items already exist here" prompt shown after
//  a Copy-to / Move-to destination is chosen, before anything touches disk. It
//  splits the collisions into folders that will MERGE and files that will be
//  REPLACED, so the user sees exactly what will happen. Reuses the shared
//  agent-dialog chrome (QtWebEngine can't reliably show window.confirm).
// ═══════════════════════════════════════════════════════════════════════════

interface Props {
  open: boolean;
  action: 'copy' | 'move';
  conflicts: CopyMoveConflict[];
  onCancel: () => void;
  onConfirm: () => void;
}

export const ConflictConfirmDialog: React.FC<Props> = ({ open, action, conflicts, onCancel, onConfirm }) => {
  if (!open) return null;
  const merges = conflicts.filter((c) => c.kind === 'merge');
  const replaces = conflicts.filter((c) => c.kind === 'replace');
  const verb = action === 'copy' ? 'Copy' : 'Move';
  return createPortal(
    <div className="agent-dialog-overlay" onPointerDown={onCancel}>
      <div className="agent-dialog" onPointerDown={(e) => e.stopPropagation()}>
        <div className="agent-dialog-title">{verb}: replace or merge existing items?</div>
        <div className="agent-dialog-body">
          <span className="agent-dialog-hint">
            The destination already contains {conflicts.length} item{conflicts.length > 1 ? 's' : ''} with the
            same name{action === 'move' ? ' — moving will overwrite them' : ''}.
          </span>
          <ul className="conflict-list">
            {merges.map((c) => (
              <li key={`m-${c.name}`} className="conflict-item merge">
                <FolderSymlink size={13} />
                <span><b>{c.name}</b> — folders will be merged</span>
              </li>
            ))}
            {replaces.map((c) => (
              <li key={`r-${c.name}`} className="conflict-item replace">
                <FileWarning size={13} />
                <span><b>{c.name}</b> — file will be replaced</span>
              </li>
            ))}
          </ul>
        </div>
        <div className="agent-dialog-actions">
          <button type="button" className="agent-dialog-btn" onClick={onCancel}>Cancel</button>
          <button type="button" autoFocus className="agent-dialog-btn danger" onClick={onConfirm}>
            {merges.length ? 'Merge & Replace' : 'Replace'}
          </button>
        </div>
      </div>
    </div>,
    document.body,
  );
};
