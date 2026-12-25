import React, { useEffect, useMemo, useRef, useState } from 'react';
import { ChevronDown, ChevronUp, Check, Search } from 'lucide-react';

// ═══════════════════════════════════════════════════════════════════════════
//  officeControls.tsx — themed, in-app building blocks shared by every office
//  canvas. QtWebEngine renders native <select>/color/dialog chrome that breaks
//  the Material-You look, so the office suite uses these custom controls
//  instead: every dropdown, popover and toggle is drawn from the live Matugen /
//  Wallust tokens (see office.css). They use onPointerDown/onMouseDown with
//  preventDefault so activating one never blurs the contentEditable editor and
//  so the caret/selection survives a formatting change.
// ═══════════════════════════════════════════════════════════════════════════

/** Close `open` when a pointer event lands outside `ref`. */
export function useOutsideClose(ref: React.RefObject<HTMLElement>, open: boolean, close: () => void) {
  useEffect(() => {
    if (!open) return;
    const onDown = (e: PointerEvent | MouseEvent) => {
      if (ref.current && !ref.current.contains(e.target as Node)) close();
    };
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') close(); };
    document.addEventListener('mousedown', onDown);
    document.addEventListener('keydown', onKey);
    return () => { document.removeEventListener('mousedown', onDown); document.removeEventListener('keydown', onKey); };
  }, [ref, open, close]);
}

export interface SelectOption { value: string; label: string; hint?: string }

interface OfficeSelectProps {
  value: string;
  options: SelectOption[];
  onChange: (v: string) => void;
  title?: string;
  placeholder?: string;
  width?: number;
  icon?: React.ReactNode;
  /** Render the menu upward (for controls near the bottom of a pane). */
  dropUp?: boolean;
  /** Show a filter box at the top of the menu (for long lists like system fonts). */
  searchable?: boolean;
  /** Fired when the menu opens (e.g. lazily load system fonts on a user gesture). */
  onOpen?: () => void;
  searchPlaceholder?: string;
}

/**
 * A fully themed dropdown. `onChange` fires on pick; the trigger and items use
 * onMouseDown + preventDefault so the surrounding editor keeps its selection.
 * When `searchable`, a filter box is shown and options are matched by label/hint.
 */
export const OfficeSelect: React.FC<OfficeSelectProps> = ({ value, options, onChange, title, placeholder, width, icon, dropUp, searchable, onOpen, searchPlaceholder }) => {
  const [open, setOpen] = useState(false);
  const [q, setQ] = useState('');
  const ref = useRef<HTMLDivElement>(null);
  const downRef = useRef<string | null>(null);
  useOutsideClose(ref, open, () => setOpen(false));
  const current = options.find(o => o.value === value);
  const shown = useMemo(() => {
    if (!searchable || !q.trim()) return options;
    const needle = q.trim().toLowerCase();
    return options.filter(o => o.label.toLowerCase().includes(needle) || (o.hint || '').toLowerCase().includes(needle));
  }, [options, q, searchable]);
  const toggle = () => {
    setOpen(o => {
      const next = !o;
      if (next) { setQ(''); onOpen?.(); }
      return next;
    });
  };
  const pick = (v: string) => { onChange(v); setOpen(false); };
  return (
    <div className="office-select-wrap" ref={ref} style={width ? { width } : undefined}>
      <button type="button" className={`office-select-btn${open ? ' is-open' : ''}`} title={title}
        onMouseDown={(e) => { e.preventDefault(); downRef.current = 'trigger'; toggle(); }}
        onClick={() => { if (downRef.current === 'trigger') { downRef.current = null; return; } toggle(); }}>
        {icon && <span className="office-select-icon">{icon}</span>}
        <span className="office-select-label">{current?.label ?? placeholder ?? ''}</span>
        <ChevronDown size={12} className="office-select-caret" />
      </button>
      {open && (
        <div className={`office-select-menu${dropUp ? ' drop-up' : ''}`} role="listbox">
          {searchable && (
            <div className="office-select-search" onMouseDown={(e) => e.stopPropagation()}>
              <Search size={12} className="office-select-search-ic" />
              <input
                className="office-select-search-input"
                autoFocus
                value={q}
                placeholder={searchPlaceholder || 'Search…'}
                spellCheck={false}
                onChange={(e) => setQ(e.target.value)}
                onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); const first = shown[0]; if (first) pick(first.value); } }}
              />
            </div>
          )}
          {shown.length === 0 && <div className="office-select-empty">No matches</div>}
          {shown.map(o => (
            <button key={o.value} type="button" role="option" aria-selected={o.value === value}
              className={`office-select-item${o.value === value ? ' is-active' : ''}`}
              onMouseDown={(e) => { e.preventDefault(); downRef.current = 'item:' + o.value; pick(o.value); }}
              onClick={() => { if (downRef.current === 'item:' + o.value) { downRef.current = null; return; } pick(o.value); }}>
              <span className="office-select-item-check">{o.value === value && <Check size={12} />}</span>
              <span className="office-select-item-text">
                <span>{o.label}</span>
                {o.hint && <span className="office-select-item-hint">{o.hint}</span>}
              </span>
            </button>
          ))}
        </div>
      )}
    </div>
  );
};

interface OfficeToggleProps {
  checked: boolean;
  onChange: (v: boolean) => void;
  label: string;
  title?: string;
}

/** A themed switch, used in the print dialog and option rows. */
export const OfficeToggle: React.FC<OfficeToggleProps> = ({ checked, onChange, label, title }) => (
  <button type="button" role="switch" aria-checked={checked} title={title}
    className={`office-toggle${checked ? ' is-on' : ''}`}
    onMouseDown={(e) => { e.preventDefault(); onChange(!checked); }}>
    <span className="office-toggle-track"><span className="office-toggle-knob" /></span>
    <span className="office-toggle-label">{label}</span>
  </button>
);

interface NumberFieldProps {
  value: string;
  onChange: (v: string) => void;
  min?: number;
  max?: number;
  placeholder?: string;
  width?: number;
  title?: string;
}

/**
 * A numeric entry with themed up/down steppers (QtWebEngine's native spinners
 * ignore the palette, so we draw our own). The value is kept as a string so an
 * empty field ("use the default") is representable; the arrows clamp to [min,max].
 */
export const OfficeNumberField: React.FC<NumberFieldProps> = ({ value, onChange, min = 0, max = 9999, placeholder, width, title }) => {
  const clamp = (n: number) => String(Math.max(min, Math.min(max, n)));
  const bump = (d: number) => {
    const cur = parseInt(value, 10);
    const base = Number.isFinite(cur) ? cur : (d > 0 ? min - 1 : max + 1);
    onChange(clamp(base + d));
  };
  return (
    <div className="office-numfield" style={width ? { width } : undefined} title={title}>
      <input className="agent-dialog-input office-numfield-input" inputMode="numeric" value={value} placeholder={placeholder}
        onChange={(e) => onChange(e.target.value.replace(/[^0-9]/g, ''))} />
      <div className="office-numfield-spin">
        <button type="button" tabIndex={-1} className="office-numfield-btn" onMouseDown={(e) => { e.preventDefault(); bump(1); }}><ChevronUp size={11} /></button>
        <button type="button" tabIndex={-1} className="office-numfield-btn" onMouseDown={(e) => { e.preventDefault(); bump(-1); }}><ChevronDown size={11} /></button>
      </div>
    </div>
  );
};
