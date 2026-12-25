import React, { useEffect, useState } from 'react';
import { createPortal } from 'react-dom';
import { FileCode, FileType2, Table2, FileText } from 'lucide-react';
import { storeActions, type NewFileFormat } from '../../store';

// ═══════════════════════════════════════════════════════════════════════════
//  NewFileDialog.tsx — the format chooser that replaces the old direct
//  "create empty Monaco tab" behaviour of the welcome canvas button, the
//  File ▸ New menu item and Ctrl+N. One instance is mounted globally (App.tsx);
//  any surface opens it by dispatching the `app:new-file-dialog` event, and it
//  hands the chosen format to storeActions.createOfficeFile(). Themed entirely
//  from the live Matugen / Wallust tokens (see office.css) so it tracks the
//  Material-You palette with no hardcoded chrome.
// ═══════════════════════════════════════════════════════════════════════════

interface Option {
  format: NewFileFormat;
  icon: React.ReactNode;
  title: string;
  hint: string;
  accent?: string;
}

const OPTIONS: Option[] = [
  { format: 'code', icon: <FileCode size={18} />, title: 'Code', hint: 'Monaco editor · .ts/.py/…' },
  { format: 'document', icon: <FileType2 size={18} />, title: 'Document', hint: 'Rich text + ruler · Writer-like · saves universal .doc' },
  { format: 'spreadsheet', icon: <Table2 size={18} />, title: 'Spreadsheet', hint: 'Grid + formulas · Calc-like · saves universal .xlsx' },
  { format: 'pdf', icon: <FileText size={18} />, title: 'PDF', hint: 'Open & view a PDF, ask the agent about it' },
];

export const NewFileDialog: React.FC = () => {
  const [open, setOpen] = useState(false);

  useEffect(() => {
    const onOpen = () => setOpen(true);
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape' && open) setOpen(false); };
    window.addEventListener('app:new-file-dialog', onOpen);
    window.addEventListener('keydown', onKey);
    return () => {
      window.removeEventListener('app:new-file-dialog', onOpen);
      window.removeEventListener('keydown', onKey);
    };
  }, [open]);

  if (!open) return null;

  const pick = (format: NewFileFormat) => {
    setOpen(false);
    void storeActions.createOfficeFile(format);
  };

  return createPortal(
    <div className="newfile-overlay" onPointerDown={() => setOpen(false)}>
      <div className="newfile-dialog" onPointerDown={(e) => e.stopPropagation()} role="dialog" aria-label="New file">
        <div className="newfile-head">
          <span className="newfile-title">New File</span>
        </div>
        <p className="newfile-sub">Choose a canvas format. Office canvases open external files and Save writes the universal format in place; ask the agent for help from the chat panel.</p>
        <div className="newfile-grid">
          {OPTIONS.map(o => (
            <button key={o.format} type="button" className="newfile-card" onClick={() => pick(o.format)}>
              <span className="newfile-card-icon">{o.icon}</span>
              <span className="newfile-card-body">
                <span className="newfile-card-title">{o.title}</span>
                <span className="newfile-card-hint">{o.hint}</span>
              </span>
            </button>
          ))}
        </div>
      </div>
    </div>,
    document.body,
  );
};
