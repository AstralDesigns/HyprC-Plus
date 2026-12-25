import React from 'react';
import { GitCompare, Check, RotateCcw, FolderOpen, Save, SaveAll, Printer, Eye, FileCode2 } from 'lucide-react';
import { useStoreSelector, storeActions, type FilePane } from '../../store';
import { bridge } from '../../bridge';
import { applyAgentEdit, discardAgentEdit } from './officeAgent';
import { type OfficeKind } from './officeInterop';

// ═══════════════════════════════════════════════════════════════════════════
//  OfficeToolbar.tsx — the standard, application-style chrome shared by every
//  office canvas. Per the product direction the agent lives in the CHAT PANEL,
//  not in a per-canvas input, so there is no assist bar here. What the canvas
//  DOES expose are the ordinary commands a user expects from Writer / Calc /
//  Impress / a PDF viewer: Open, Save (which writes the universal format in
//  place), Save As, Print, plus a Source ⇄ Office toggle so the agent-editable
//  text master is inspectable. The only agent affordance kept on-canvas is
//  `AgentEditBanner`, which surfaces a proposed revision that arrived through
//  the chat pipeline so the user can Apply / Discard it in place.
// ═══════════════════════════════════════════════════════════════════════════

interface BannerProps {
  paneId: string;
  path?: string;
}

export const AgentEditBanner: React.FC<BannerProps> = ({ paneId, path }) => {
  const edit = useStoreSelector(s => (path ? s.pendingFiles[path] : undefined));
  if (!edit) return null;
  return (
    <div className="office-edit-banner">
      <GitCompare size={14} className="office-edit-banner-icon" />
      <span className="office-edit-banner-text">
        Agent proposed changes
        <b className="office-diff-add"> +{edit.additions}</b>
        <b className="office-diff-del"> −{edit.deletions}</b>
      </span>
      <div className="office-edit-banner-actions">
        <button type="button" className="office-btn office-btn-accent" onClick={() => applyAgentEdit(paneId, edit)}>
          <Check size={13} /> Apply
        </button>
        <button type="button" className="office-btn" onClick={() => discardAgentEdit(edit)}>
          <RotateCcw size={13} /> Discard
        </button>
      </div>
    </div>
  );
};

interface ChromeProps {
  pane: FilePane;
  kind: OfficeKind;
  /** Format-specific buttons rendered on the left (per-canvas). */
  children?: React.ReactNode;
}

/**
 * The command bar. `children` holds the canvas-specific formatting controls;
 * the right side is the shared Open / Save / Save As / Print cluster and the
 * Office ⇄ Source view toggle. Saving already writes the universal format, so
 * there is no separate Export command.
 */
export const OfficeChrome: React.FC<ChromeProps> = ({ pane, children }) => {
  const mode = pane.officeMode === 'source' ? 'source' : 'office';

  const onOpen = async () => {
    try {
      const picked = await bridge.openFileDialog({ directory: false });
      if (picked) storeActions.openFileByPath(picked);
    } catch (e) { console.warn('open failed:', e); }
  };

  const onSaveAs = async () => {
    try { await storeActions.saveFileAs(pane.id); } catch (e) { console.warn('save-as failed:', e); }
  };

  const onPrint = () => storeActions.printOffice(pane.id);

  return (
    <div className="office-toolbar-row">
      <div className="office-format-bar">{children}</div>
      <div className="office-chrome-actions">
        <button type="button" className="office-icon-btn office-chrome-icon" title="Open a file" aria-label="Open" onClick={onOpen}>
          <FolderOpen size={15} />
        </button>
        <button type="button" className="office-icon-btn office-chrome-icon" title="Save (writes the universal format in place)" aria-label="Save" onClick={() => storeActions.saveFile(pane.id)}>
          <Save size={15} />
        </button>
        <button type="button" className="office-icon-btn office-chrome-icon" title="Save As… (choose a new file)" aria-label="Save As" onClick={onSaveAs}>
          <SaveAll size={15} />
        </button>
        <button type="button" className="office-icon-btn office-chrome-icon" title="Print" aria-label="Print" onClick={onPrint}>
          <Printer size={15} />
        </button>
        {/* Floating rounded pill, mirroring the markdown code/preview toggle. */}
        <div className="office-mode-pill" role="group" aria-label="View mode">
          <button
            type="button"
            className={`office-mode-pill-btn ${mode === 'office' ? 'is-active' : ''}`}
            onClick={() => storeActions.setOfficeMode(pane.id, 'office')}
            title="Office view"
            aria-label="Office view"
          >
            <Eye size={14} />
          </button>
          <button
            type="button"
            className={`office-mode-pill-btn ${mode === 'source' ? 'is-active' : ''}`}
            onClick={() => storeActions.setOfficeMode(pane.id, 'source')}
            title="Source view (agent-editable text master)"
            aria-label="Source view"
          >
            <FileCode2 size={14} />
          </button>
        </div>
      </div>
    </div>
  );
};

/**
 * Source view for the toggle: the plain-text master (HTML / CSV / slides
 * Markdown) the active agent reads and diffs, shown in a monospace editor so a
 * human can inspect or hand-edit exactly what gets persisted and re-exported.
 */
export const OfficeSourceEditor: React.FC<{ pane: FilePane; language: string }> = ({ pane, language }) => (
  <div className="office-source">
    <div className="office-source-tag">{language} · agent-editable master</div>
    <textarea
      className="office-source-text"
      value={pane.content}
      readOnly={pane.isReadOnly}
      spellCheck={false}
      onChange={(e) => storeActions.updatePaneContent(pane.id, e.target.value)}
    />
  </div>
);
