// ═══════════════════════════════════════════════════════════════════════════
//  csvGrid.ts — CSV (RFC4180) parsing/serialization plus a compact spreadsheet
//  formula evaluator, so the SpreadsheetCanvas is a real Calc-like surface
//  rather than a dumb text grid. Formulas are stored inline in the CSV (a cell
//  whose text starts with '='), which keeps the on-disk format plain and lets
//  the agent author/edit formulas as ordinary text. The evaluator supports
//  arithmetic, parentheses, cell refs (A1 / $B$2), ranges (A1:B3), and the
//  SUM / AVERAGE / MIN / MAX / COUNT / PRODUCT functions; it is cycle-guarded.
// ═══════════════════════════════════════════════════════════════════════════

export function parseCSV(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let field = '';
  let inQuotes = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (inQuotes) {
      if (c === '"') {
        if (text[i + 1] === '"') { field += '"'; i++; }
        else inQuotes = false;
      } else field += c;
    } else if (c === '"') inQuotes = true;
    else if (c === ',') { row.push(field); field = ''; }
    else if (c === '\n') { row.push(field); rows.push(row); row = []; field = ''; }
    else if (c === '\r') { /* skip; handled by \n */ }
    else field += c;
  }
  if (field.length > 0 || row.length > 0) { row.push(field); rows.push(row); }
  if (rows.length === 0) rows.push([]);
  return rows;
}

function needQuote(f: string): boolean {
  return /[",\n\r]/.test(f);
}

export function serializeCSV(rows: string[][]): string {
  return rows.map(r => r.map(f => (needQuote(f) ? '"' + f.replace(/"/g, '""') + '"' : f)).join(',')).join('\n') + '\n';
}

// ── cell addressing ──────────────────────────────────────────────────────────
export function colLabel(index: number): string {
  let s = '';
  let n = index;
  do {
    s = String.fromCharCode(65 + (n % 26)) + s;
    n = Math.floor(n / 26) - 1;
  } while (n >= 0);
  return s;
}

export function parseRef(ref: string): { r: number; c: number } | null {
  const m = /^\$?([A-Za-z]+)\$?(\d+)$/.exec(ref.trim());
  if (!m) return null;
  const letters = m[1].toUpperCase();
  let c = 0;
  for (let i = 0; i < letters.length; i++) c = c * 26 + (letters.charCodeAt(i) - 64);
  return { r: parseInt(m[2], 10) - 1, c: c - 1 };
}

// Raw numeric view of a cell for math (empty/NaN → 0 for SUM-like, NaN for refs).
function numeric(rows: string[][], r: number, c: number, visiting: Set<string>): number {
  const v = rawValue(rows, r, c, visiting);
  const n = typeof v === 'number' ? v : parseFloat(v);
  return Number.isFinite(n) ? n : NaN;
}

// Fully-resolved value of a cell (evaluates nested formulas). Returns number or string.
export function rawValue(rows: string[][], r: number, c: number, visiting: Set<string> = new Set()): string | number {
  const raw = rows[r]?.[c];
  if (raw == null || raw === '') return '';
  if (raw[0] !== '=') return raw;
  const key = `${r},${c}`;
  if (visiting.has(key)) return '#CYCLE!';
  visiting.add(key);
  try {
    return evaluate(raw.slice(1), rows, visiting);
  } catch {
    return '#ERR!';
  } finally {
    visiting.delete(key);
  }
}

export function displayValue(rows: string[][], r: number, c: number): string {
  const v = rawValue(rows, r, c);
  if (typeof v === 'number') {
    if (!Number.isFinite(v)) return '#NUM!';
    return Number.isInteger(v) ? String(v) : String(Math.round(v * 1e6) / 1e6);
  }
  return v;
}

// ── tiny recursive-descent formula evaluator ──────────────────────────────────
type Tok = { t: 'num'; v: number } | { t: 'ref'; a: string } | { t: 'fn'; v: string }
         | { t: 'op'; v: string } | { t: 'lp' } | { t: 'rp' } | { t: 'colon' } | { t: 'comma' };

function tokenize(src: string): Tok[] {
  const toks: Tok[] = [];
  let i = 0;
  while (i < src.length) {
    const c = src[i];
    if (c === ' ' || c === '\t') { i++; continue; }
    if (/[0-9.]/.test(c)) {
      let j = i; while (j < src.length && /[0-9.]/.test(src[j])) j++;
      toks.push({ t: 'num', v: parseFloat(src.slice(i, j)) }); i = j; continue;
    }
    if (/[A-Za-z$]/.test(c)) {
      let j = i; while (j < src.length && /[A-Za-z0-9$]/.test(src[j])) j++;
      const word = src.slice(i, j);
      const k = i; // lookahead for '(' → function
      let m = j; while (m < src.length && src[m] === ' ') m++;
      if (src[m] === '(' && !/^\$?[A-Za-z]+\$?\d+$/.test(word)) toks.push({ t: 'fn', v: word.toUpperCase() });
      else toks.push({ t: 'ref', a: word });
      i = j; void k; continue;
    }
    if (c === '(') { toks.push({ t: 'lp' }); i++; continue; }
    if (c === ')') { toks.push({ t: 'rp' }); i++; continue; }
    if (c === ',') { toks.push({ t: 'comma' }); i++; continue; }
    if (c === ':') { toks.push({ t: 'colon' }); i++; continue; }
    if ('<>='.includes(c)) {
      if (c === '<' && (src[i + 1] === '>' || src[i + 1] === '=')) { toks.push({ t: 'op', v: src[i + 1] === '=' ? '<=' : '<>' }); i += 2; continue; }
      if (c === '>' && src[i + 1] === '=') { toks.push({ t: 'op', v: '>=' }); i += 2; continue; }
      toks.push({ t: 'op', v: c }); i++; continue;
    }
    if ('+-*/^'.includes(c)) { toks.push({ t: 'op', v: c }); i++; continue; }
    i++; // drop unknown
  }
  return toks;
}

function cellRange(rows: string[][], a: string, b: string, visiting: Set<string>): number[] {
  const p = parseRef(a), q = parseRef(b);
  const out: number[] = [];
  if (!p || !q) return out;
  const r0 = Math.min(p.r, q.r), r1 = Math.max(p.r, q.r);
  const c0 = Math.min(p.c, q.c), c1 = Math.max(p.c, q.c);
  for (let r = r0; r <= r1; r++) for (let c = c0; c <= c1; c++) {
    const n = numeric(rows, r, c, visiting);
    if (Number.isFinite(n)) out.push(n);
  }
  return out;
}

function refValue(rows: string[][], a: string, visiting: Set<string>): number {
  const p = parseRef(a);
  if (!p) return NaN;
  const n = numeric(rows, p.r, p.c, visiting);
  return Number.isFinite(n) ? n : 0;
}

export function evaluate(expr: string, rows: string[][], visiting: Set<string> = new Set()): number {
  const toks = tokenize(expr);
  let pos = 0;
  const peek = () => toks[pos];
  const eat = () => toks[pos++];

  function parsePrimary(): number {
    const tk = peek();
    if (!tk) return NaN;
    if (tk.t === 'num') { eat(); return tk.v; }
    if (tk.t === 'op' && (tk.v === '-' || tk.v === '+')) {
      eat(); const v = parseUnary(); return tk.v === '-' ? -v : v;
    }
    if (tk.t === 'lp') { eat(); const v = parseCompare(); if (peek()?.t === 'rp') eat(); return v; }
    if (tk.t === 'fn') { eat(); const name = tk.v; if (peek()?.t === 'lp') eat(); const args = parseArgs(); if (peek()?.t === 'rp') eat(); return applyFn(name, args); }
    if (tk.t === 'ref') { eat(); return refValue(rows, tk.a, visiting); }
    eat(); return NaN;
  }

  function parseArgs(): { nums: number[]; groups: number[][] } {
    const nums: number[] = [];
    const groups: number[][] = [];
    // Each top-level argument is either a range (start:ref colon ref end) which
    // expands to a numeric group, or a scalar expression.
    while (peek() && peek()!.t !== 'rp') {
      const a = peek();
      const nxt = toks[pos + 1];
      if (a && a.t === 'ref' && nxt && nxt.t === 'colon') {
        const startRef = a.a;
        eat(); // start ref
        eat(); // colon
        const endTok = peek();
        if (endTok && endTok.t === 'ref') { eat(); groups.push(cellRange(rows, startRef, endTok.a, visiting)); }
        else groups.push([]);
      } else {
        nums.push(parseCompare());
      }
      if (peek()?.t === 'comma') eat();
    }
    return { nums, groups };
  }

  function applyFn(name: string, args: { nums: number[]; groups: number[][] }): number {
    // Scalar functions read their arguments positionally (before the aggregate
    // flattening below), so IF/ROUND/etc. keep argument order and truthiness.
    const n = args.nums;
    switch (name) {
      case 'IF': { const [cond, a, b] = n; return cond ? (a ?? 1) : (b ?? 0); }
      case 'ABS': return Math.abs(n[0]);
      case 'ROUND': { const f = Math.pow(10, n[1] ?? 0); return Math.round(n[0] * f) / f; }
      case 'SQRT': return Math.sqrt(n[0]);
      case 'POWER': case 'POW': return Math.pow(n[0], n[1]);
    }
    let all: number[] = [...args.nums];
    for (const g of args.groups) all = all.concat(g);
    all = all.filter(Number.isFinite);
    switch (name) {
      case 'SUM': return all.reduce((s, x) => s + x, 0);
      case 'AVERAGE': return all.length ? all.reduce((s, x) => s + x, 0) / all.length : NaN;
      case 'MIN': return all.length ? Math.min(...all) : NaN;
      case 'MAX': return all.length ? Math.max(...all) : NaN;
      case 'COUNT': return all.length;
      case 'PRODUCT': return all.reduce((s, x) => s * x, 1);
      default: return NaN;
    }
  }

  function parseCompare(): number {
    let left = parseAdd();
    for (;;) {
      const tk = peek();
      if (!tk || tk.t !== 'op' || !['<', '>', '<=', '>=', '=', '<>'].includes(tk.v)) break;
      const op = tk.v; eat();
      const right = parseAdd();
      left = op === '<' ? (left < right ? 1 : 0)
        : op === '>' ? (left > right ? 1 : 0)
        : op === '<=' ? (left <= right ? 1 : 0)
        : op === '>=' ? (left >= right ? 1 : 0)
        : op === '=' ? (left === right ? 1 : 0)
        : (left !== right ? 1 : 0);
    }
    return left;
  }
  function parseAdd(): number {
    let left = parseMult();
    for (;;) {
      const tk = peek();
      if (!tk || tk.t !== 'op' || (tk.v !== '+' && tk.v !== '-')) break;
      const op = tk.v; eat();
      const right = parseMult();
      left = op === '+' ? left + right : left - right;
    }
    return left;
  }
  function parseMult(): number {
    let left = parseUnary();
    for (;;) {
      const tk = peek();
      if (!tk || tk.t !== 'op' || (tk.v !== '*' && tk.v !== '/' && tk.v !== '^')) break;
      const op = tk.v; eat();
      const right = parseUnary();
      left = op === '*' ? left * right : op === '/' ? left / right : Math.pow(left, right);
    }
    return left;
  }
  function parseUnary(): number {
    const tk = peek();
    if (tk?.t === 'op' && (tk.v === '-' || tk.v === '+')) { eat(); const v = parseUnary(); return tk.v === '-' ? -v : v; }
    return parsePrimary();
  }

  return parseCompare();
}
