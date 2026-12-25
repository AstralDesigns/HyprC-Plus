import { storeActions, getStore, type PendingFileEdit } from '../../store';

// ═══════════════════════════════════════════════════════════════════════════
//  officeAgent.ts — glue between the office-suite canvases and the active
//  agent. The agent is driven from the CHAT PANEL, not a per-canvas input, so
//  this module keeps only what the canvases genuinely need:
//    • pushToComposer — hand a block of grounded context (e.g. extracted PDF
//      text) to the chat composer for the user to review and send.
//    • the pending-edit helpers — when the agent edits the underlying file it
//      registers a pending diff keyed by path; the canvas reads that and offers
//      an inline Apply / Discard banner so revisions round-trip through the
//      same text buffer the canvas renders.
// ═══════════════════════════════════════════════════════════════════════════

/** Fill the chat composer with `text` and hand it focus (no auto-send). */
export function pushToComposer(text: string) {
  window.dispatchEvent(new CustomEvent('composer_set_text', { detail: text }));
}

/** The pending agent edit for a saved file path, if any. */
export function pendingEditFor(path?: string): PendingFileEdit | undefined {
  if (!path) return undefined;
  return getStore().pendingFiles[path];
}

/** Apply the agent's proposed text into the pane buffer and accept the diff. */
export function applyAgentEdit(paneId: string, edit: PendingFileEdit) {
  storeActions.updatePaneContent(paneId, edit.newContent);
  void storeActions.acceptFile(edit.path);
}

/** Discard the agent's proposed edit (restores disk state to the pane). */
export function discardAgentEdit(edit: PendingFileEdit) {
  void storeActions.rejectFile(edit.path);
}
