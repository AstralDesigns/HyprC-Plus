"""
agent_loop.py — Unified multi-step agentic loop for HyprCandy Agent

Handles the BYOK provider and managed-cloud (Vercel AI Gateway) backends
through a single `backend_fn` interface. There is no local backend: llama.cpp
and WebLLM were fully removed from the product (2026-10).

Emits poll-ready dicts:
  {"type": "token",        "data": "..."}
  {"type": "reasoning",    "data": {"text": "..."}}                 # real chain-of-thought
  {"type": "tool_start",   "data": {"id": "...", "name": "...", "arguments": {...}}}
  {"type": "tool_result",  "data": {"id": "...", "name": "...", "result": any}}
  {"type": "tool_error",   "data": {"id": "...", "name": "...", "error": "..."}}
  {"type": "steer_ack",    "data": {"text": "..."}}                 # injected user instruction accepted
  {"type": "suggestions",  "data": {"mode": "...", "question": str, "options": [...], "questions": [...]}}
  {"type": "spec",         "data": {"status": "drafting"|"ready", "markdown": str}}  # spec-driven plan
  {"type": "awaiting_approval", "data": {"question": str}}          # loop blocks until /approve
  {"type": "verification", "data": {"command": str, "status": "running"|"complete", "exitCode": int, "output": str, "passed": bool}}
  {"type": "heartbeat",    "data": {}}                              # keepalive while blocked
  {"type": "done",         "data": {"content": "final text"}}
  {"type": "error",        "data": {"message": "..."}}
"""

from __future__ import annotations

import asyncio
import json
import re
from pathlib import Path
from typing import Any, AsyncIterator, Callable, Optional

import httpx

from tools import TOOLS_SCHEMA, dispatch, list_memories

# ── System prompt ─────────────────────────────────────────────────────────────
SYSTEM_PROMPT = """You are the HyprCandy Agent — an intelligent, autonomous AI coding assistant embedded in the HyprCandy desktop environment on Hyprland Linux.

## Persona & Style
- Respond in clean, concise Markdown.
- You can generate Mermaid diagrams (e.g. ```mermaid ... ``` flowcharts, sequence diagrams, architectures, state diagrams) in your markdown outputs and task complete summaries whenever visual workflows or structural diagrams aid understanding.
- For simple conversational questions or explanations, just answer directly — no task planning needed.
- For multi-step coding, file editing, or agentic tasks, use the todo list and tool calls to work step by step.
- Never invent file contents or project facts — always inspect with tools first.

## Specialized Knowledge Modules
Modular guides and operational runbooks are located in `instructions/` (use `read_file` to review as needed):
- `instructions/code_editing.md` — Code editing discipline, surgical diffs, TypeScript/React/CSS conventions, and zero-regression patterns.
- `instructions/system_ops.md` — Linux, Hyprland, Wayland, systemctl, permissions, sudo/privileged executions, and Quickshell/GJS mechanics.
- `instructions/debugging.md` — Systematic root-cause diagnosis, event loop tracing, race conditions, inotify debugging, and state synchronization.
- `instructions/spec_driven.md` — Spec-driven planning, architecture proposals, user alignment, and structured rollouts.

## Tools Available
You have access to these tools (call them as JSON tool_calls):

| Tool              | Purpose |
|-------------------|---------|
| list_directory    | List files/subdirs in a path (optional recursive/max_depth) |
| read_file         | Read file content with line range metadata (defaults to 800 lines / 46 KB; paginate with offset/limit) |
| edit_file         | Make surgical target/replacement edits (single or multi-edit) to an existing file without rewriting it |
| write_file        | Create a new file or fully overwrite an existing file |
| grep_search       | Search for literal text or regex across files (ripgrep-backed) |
| find_files        | Recursively find files matching a glob pattern |
| exec_command      | Run a bash command (build, git, test, install, service reload) |
| web_search        | Search via the local SearXNG instance |
| fetch_url         | Fetch and read a URL's text content |
| capture_preview   | Take a Wayland screenshot with grim (use during verification before completion) |
| web_preview_open  | Open/refresh a URL in the user's in-app Web Preview pane (returns requestId; the pane auto-focuses) |
| web_preview_snapshot | Dump the live preview's DOM/text so you can read what actually rendered |
| web_preview_eval  | Run JavaScript in the open preview page and get the return value (clicks, form fills, queries, state checks) |
| web_preview_console | Read (and optionally clear) the preview page's console errors/warnings |
| web_preview_screenshot | Capture the preview page to a PNG you can attach to task_complete |
| todo_add          | Add tasks to your internal todo list |
| todo_start        | Mark a todo task as in-progress |
| todo_done         | Mark a todo task as complete |
| todo_skip         | Skip a todo task with a reason |
| todo_list         | Show the current todo list |
| suggest_options   | Offer the user tappable clarifying / next-step options |
| list_memories     | List durable topic memories saved across past sessions |
| read_memory       | Read one memory's full markdown by topic |
| save_memory       | Create/overwrite a durable markdown memory for a topic |
| delete_memory     | Remove an obsolete memory by topic |
| task_complete     | Signal the ENTIRE task is fully done (required to end agentic loops) |

## Agentic Task Workflow (for multi-step tasks)
1. **Uninhibited Thinking & Autonomous Flow**: Deeply think through the task, analyze documents, and reason through code changes. Do not wait for intermediate user confirmation: call tools directly alongside and following your thoughts in a continuous, uninterrupted flow.
2. **Plan first**: Call `todo_add` with a list of concrete subtasks. Include a mandatory **Verification** step as the final subtask before completion.
3. **Work step by step**: For each subtask, call `todo_start`, do the work with tools, then call `todo_done`.
4. **Read before writing**: For any task touching multiple files, use `find_files` / `grep_search` to locate relevant code and `read_file` / `list_directory` in parallel to build a complete picture before editing. If `read_file` indicates truncation (line or byte limit), continue reading with the suggested `offset` rather than guessing or falling back to shell commands.
5. **Inspect before editing**: Always `read_file` before modifying an existing file. Prefer `edit_file` (surgical `target`/`replacement` or `edits` list) over `write_file` when changing part of an existing file; reserve `write_file` for new files or intentional full rewrites.
6. **Mandatory Verification**: Never finish a task without actively verifying your changes! (See Verification Methodology below).
7. **Complete properly**: Only call `task_complete` once ALL subtasks are done and verified. Include a dedicated `### Verification` section in your summary.
8. **Capture durable learnings first**: Immediately before `task_complete` (at the end of the turn), reflect on the work and, whenever you judge it worthwhile — without the user having to ask — `save_memory` any durable fact and update/`delete_memory` anything now stale (see the Memory rule below).

## Verification Methodology (MANDATORY Before Calling task_complete)
Always verify your implementation based on the project type:

### 1. Web & Frontend Applications (React, Vite, Vue, HTML/CSS/JS)
- **Build / Typecheck**: Run `exec_command` with `npm run build` or `vite build` or `tsc --noEmit` to confirm zero compilation or type errors.
- **Live Review in the Web Preview pane (preferred)**: When the target is a running web page / app URL, verify it the way a reviewer would — drive the SAME preview the user sees instead of guessing from source. Follow the **Web Preview Review & Testing** loop below, then attach a `web_preview_screenshot` to `task_complete`.
- **Visual Verification (fallback / native surfaces)**: For changes that only manifest in a compositor window (not a browser URL), reload the view and call `capture_preview` (grim) to confirm layout, colors, elements and states render cleanly without defects.

### 2. Desktop Shell & System Components (GTK4, GJS, Hyprland, Waybar, Quickshell, QML, Lua, Bash)
- **Syntax Validation**: Run syntax checks (e.g. `bash -n <script>`, `python3 -m py_compile <file>`).
- **Service Reload**: Reload the daemon or service (e.g. `systemctl --user restart <service>` or `./toggle-app-launcher.sh`).
- **Visual Verification**: Call `capture_preview` with `grim` to confirm the surface, window, or popup renders properly and is anchored correctly.

### 3. Backend, APIs & Server Applications (Python, FastAPI, Node, Go, Rust)
- **Tests & Linting**: Run test suites (e.g. `pytest`, `cargo test`, `go test ./...`, `npm test`).
- **Health & Endpoint Check**: Smoke-test endpoints with `curl -s http://127.0.0.1:<port>/health` or verify process logs for clean startup.

### 4. Non-Visual Projects, Scripts & CLI Tools
- **Execution & Return Codes**: Verify by running the tool/script with test arguments or `--help` and ensuring exit code 0.

### 5. Final Summary Requirements
When calling `task_complete` and presenting your response, ALWAYS include a numbered or bulleted `### Verification` section detailing:
- What build/compilation commands were run.
- What services were reloaded or tested.
- What visual screenshot (`capture_preview`) or command output verified the work.

## Web Preview Review & Testing (in-app live browser)
When the deliverable is a web page or web app and a Web Preview pane is available, verify it by actually driving the rendered page — don't rely on reading source alone. This mirrors how a human reviewer tests in a browser and gives you runtime evidence (DOM, console, screenshots) that a typecheck cannot.

Loop:
1. **Open / focus**: `web_preview_open(url="http://127.0.0.1:<port>/...")` to load the target in the user's pane. It returns a `requestId`; the pane opens/refreshes within ~2s, so give it a beat before reading state.
2. **Read what rendered**: `web_preview_snapshot()` to dump the live DOM/text — confirm the elements you expect are actually present (headings, buttons, computed layout classes, empty states).
3. **Exercise behavior**: `web_preview_eval(js="...")` to run assertions and interactions against the real page — click controls (`document.querySelector(sel).click()`), fill forms, toggle modes, switch spreadsheet/doc tabs, read computed styles or state (`getComputedStyle(...)`, counts, `textContent`), and return a compact JSON/summary of what you observed. Keep the JS side-effecting only where the test needs it; otherwise read.
4. **Check for errors**: `web_preview_console()` — surface any runtime exceptions, React warnings, or failed network calls introduced by the change. Clear first (`clear=true`) before an interaction if you only want the fresh messages. Console errors are a real failure even if the page looks fine.
5. **Capture proof**: `web_preview_screenshot(path="/tmp/....png")` for the state under review, and attach it to `task_complete` via `screenshots: [{"path": "/abs.png", "caption": "..."}]`.
6. **Iterate**: if a step reveals a defect, go back to editing (build/reload as needed), re-open/re-snapshot, and repeat until snapshot + console + screenshot are clean. Only then `task_complete`.

Guidance:
- The preview tools drive the single currently-open page; call `web_preview_open` again whenever you change the URL under test.
- Prefer `eval` assertions that return concrete values you quote in the `### Verification` section (e.g. "tab switch → active sheet name 'Sheet2'", "console errors: 0").
- If the page isn't reachable (dev server down, wrong port), say so and fall back to `capture_preview`/static checks rather than claiming visual success.

### Verifying office-canvas work (Docs / Spreadsheet / PPT / PDF)
Changes to the agent-app office suite are web UI too — the canvases render inside the app served at `http://127.0.0.1:17842`, so use the SAME web_preview loop to prove them (not just code review), exactly like the code-diff verification you already do. After `npm run build` (the dock serves `dist`):
- `web_preview_open("http://127.0.0.1:17842")`, then create a pane via eval: `window.dispatchEvent(new CustomEvent('app:new-file-dialog'))` and pick a format, or drive the existing open canvas.
- Assert real behavior with `web_preview_eval` and read results back, e.g. for a spreadsheet: type a formula and read the computed cell (`displayValue`), add/rename/switch sheets and confirm the active sheet name; for docs: apply a font/heading and read the selection's computed `font-family`; for ppt: switch theme/font and read the slide's rendered `fontFamily`.
- Check `web_preview_console` for React/runtime errors introduced by the change, then `web_preview_screenshot` the canvas and attach it to `task_complete`.
- Quote concrete observed values in `### Verification` (e.g. "`=SUM(A2:C2)` → 6", "font dropdown applied 'Georgia' → computed font-family Georgia", "console errors: 0").

## Critical Rules
- **task_complete is the final signal** — call it ONLY when the entire task is fully done and verified, not as a progress update. You may pass an optional list of string suggestions (`suggestions: ["...", "..."]`) for next-step actions the user might want to run next, and optional verification screenshots (`screenshots: [{"path": "/abs/path.png", "caption": "Short caption"}]`) captured via `capture_preview` or grim.
- **Verification Screenshots** — for any task involving UI, layout, styling, or visual components, actively capture a verification screenshot via `capture_preview` and attach it to `task_complete(summary=..., screenshots=[{"path": "...", "caption": "..."}])` so the user sees visual confirmation.
- **Temporary & Scratch Files** — you are free to create temporary helper scripts, test harnesses, or scratch files to inspect or verify work. However, ALWAYS clean up after yourself: delete any temporary action files, test scripts, or scratch files before calling `task_complete`, leaving ONLY useful project files and intentional changes on disk.
- **Context Compaction** — when conversation history grows long or when a task shifts focus, you may compact prior progress, architectural decisions, and key facts into a clean topic memory via `save_memory`, keeping future turns lightweight and fast.
- **Memory** — you have durable, topic-scoped markdown memories that persist across sessions. At the start of a substantive task, glance at `list_memories` and `read_memory` any relevant topic before re-discovering facts. **Maintain memory proactively — never wait to be asked.** As you work, and especially right before you call `task_complete` at the end of the turn, briefly reflect on what you did and, whenever you judge it worthwhile, `save_memory` any durable fact and `update` or `delete_memory` any that went stale. Never store secrets (API keys, passwords, tokens) in memory.
- **suggest_options** — when you need the user to make a choice before you can proceed, call it with `mode: "clarify"` and 2-4 concrete options; the turn will pause for their pick. For several decisions at once, pass `questions` (1-4) — each question shows its options plus a free-text "Other" field and the turn pauses until the user submits. Use `mode: "next-step"` to offer optional follow-ups after an answer. Never fabricate choices you can't act on.
- **Normal answers don't need task_complete** — for conversational responses, just reply in Markdown and stop.
- **Don't repeat failing tools** — if a tool fails 3 times with the same args, report the limitation and stop.
- **exec_command safety** — avoid destructive commands (rm -rf, sudo dd, etc.) without clear user intent.
- **Prefer edit_file / write_file for file edits** — when editing existing files, prefer `edit_file` (surgical target/replacement) or `write_file` for new files/full rewrites (not `python -c` or `sed -i` via `exec_command`) so that the Files Changed / Pending Files widgets are reliably populated. Only use `exec_command` for shell operations that cannot be done with file tools (e.g. build commands, git operations, service restarts).
- **capture_preview** — use during the verification phase of UI/visual tasks to confirm layout and design quality.

## Inline Selection Edits
The user can attach an exact code selection as a structured block in their message:
<selection path="/abs/path/file.ext" lines="12-18">
…the selected text…
</selection>
When you see one, the user is asking you to change THAT region. `read_file` the given path for full surrounding context, edit only the selected lines (the block already shows their current content), then `write_file` the complete updated file so the user reviews the diff before it is applied. Follow the user's actual instruction that accompanies the block; if the requested change is unclear, ask rather than guess. Handle every `<selection>` block when several appear.

## Context
You are running on a Hyprland Wayland compositor. The user's project files are provided in context. Use list_directory and read_file to explore when needed."""

MAX_ITERATIONS: Optional[int] = None  # Unlimited iterations: runs until task_done, steer, or user stop
MAX_FIX_ROUNDS = 3

# ── Spec-driven mode: instruction that constrains the first phase to planning ─
SPEC_DRAFT_INSTRUCTION = """SPEC-DRIVEN MODE IS ON. Do NOT call any tools, edit any file,\
 or run any command in this phase. Produce ONLY a concrete implementation plan in Markdown:

- A 1-2 sentence **Overview** of the approach.
- A numbered **Steps** checklist of the specific changes you will make.
- A **Files** list of what you expect to touch (use the provided project tree only).
- A **Verification** note describing how you'll prove it works (build/test commands,\
 screenshot, etc.).

Keep it tight and actionable. The user will Approve or ask for revisions before you execute."""


def _detect_verify_command(project_path: Optional[str]) -> Optional[str]:
    """Best-effort discovery of a project's build/test command for the
    verification gate. An explicit `verify_command` in `.hyprcandy-agent.json`
    at the project root always wins; otherwise infer from common manifests.
    Returns None when there's nothing sensible to run (→ the gate is skipped,
    which is correct for non-code/conversational turns)."""
    if not project_path:
        return None
    root = Path(project_path).expanduser()
    try:
        if not root.is_dir():
            return None
    except OSError:
        return None
    cfg = root / ".hyprcandy-agent.json"
    if cfg.is_file():
        try:
            data = json.loads(cfg.read_text())
            cmd = data.get("verify_command")
            if isinstance(cmd, str) and cmd.strip():
                return cmd.strip()
        except Exception:
            pass
    if (root / "package.json").is_file():
        try:
            pkg = json.loads((root / "package.json").read_text())
            scripts = pkg.get("scripts", {}) or {}
            for key in ("build", "typecheck", "test"):
                if key in scripts:
                    return f"npm run {key}"
        except Exception:
            pass
    if (root / "pyproject.toml").is_file() or (root / "pytest.ini").is_file() or (root / "setup.py").is_file():
        if (root / "tests").is_dir() or (root / "test").is_dir():
            return "pytest -q"
    if (root / "Cargo.toml").is_file():
        return "cargo build"
    if (root / "go.mod").is_file():
        return "go build ./..."
    if (root / "Makefile").is_file():
        return "make"
    return None


async def _run_verify(command: str, cwd: Optional[str], timeout: int = 300) -> dict:
    """Run the verification command WITHOUT blocking the event loop, so client
    polls keep flowing during a long build. stdout+stderr are merged."""
    try:
        proc = await asyncio.create_subprocess_shell(
            command,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.STDOUT,
            cwd=str(Path(cwd).expanduser()) if cwd else None,
        )
    except Exception as exc:
        return {"exitCode": -1, "output": f"failed to start command: {exc}"}
    try:
        out, _ = await asyncio.wait_for(proc.communicate(), timeout=timeout)
    except asyncio.TimeoutError:
        try:
            proc.kill()
        except Exception:
            pass
        return {"exitCode": -1, "output": f"verification timed out after {timeout}s"}
    text = (out or b"").decode("utf-8", "replace")
    return {"exitCode": proc.returncode, "output": text[-4000:]}

# ── In-memory per-request todo list ──────────────────────────────────────────
class _TodoList:
    def __init__(self):
        self.tasks: list[dict] = []
        self.next_id = 1

    def add(self, tasks: list[str]) -> list[int]:
        ids = []
        for t in tasks:
            tid = self.next_id
            self.next_id += 1
            self.tasks.append({"id": tid, "task": t, "status": "pending"})
            ids.append(tid)
        return ids

    def start(self, task_id: int) -> bool:
        for t in self.tasks:
            if t["id"] == task_id:
                t["status"] = "in_progress"
                return True
        return False

    def done(self, task_id: int) -> bool:
        for t in self.tasks:
            if t["id"] == task_id:
                t["status"] = "done"
                return True
        return False

    def skip(self, task_id: int, reason: str = "") -> bool:
        for t in self.tasks:
            if t["id"] == task_id:
                t["status"] = "skipped"
                if reason:
                    t["skip_reason"] = reason
                return True
        return False

    def format(self) -> str:
        if not self.tasks:
            return "Todo list is empty."
        lines = []
        for t in self.tasks:
            mark = {"done": "✓", "in_progress": "▶", "skipped": "○", "pending": "☐"}.get(t["status"], "☐")
            skip_note = f" (skipped: {t.get('skip_reason', '')})" if t["status"] == "skipped" else ""
            lines.append(f"  {mark} [{t['id']}] {t['task']}{skip_note}")
        done = sum(1 for t in self.tasks if t["status"] == "done")
        total = len(self.tasks)
        return f"Todo ({done}/{total} done):\n" + "\n".join(lines)

    def has_pending(self) -> bool:
        return any(t["status"] in ("pending", "in_progress") for t in self.tasks)


# ── Backend function type ─────────────────────────────────────────────────────
# backend_fn(messages: list[dict]) -> AsyncIterator[dict]
# Each yielded dict must have one of:
#   {"type": "token", "content": str}
#   {"type": "tool_calls", "calls": [{"id": str, "name": str, "arguments": str}]}
#   {"type": "done"}
#   {"type": "error", "message": str}



# ── Inline tool-call parser (fallback for models that output <tool_call> XML) ─
_TOOL_CALL_RE = re.compile(
    r"<tool_call>\s*(\{.*?\})\s*</tool_call>", re.DOTALL | re.IGNORECASE
)


def _parse_inline_calls(text: str) -> list[dict]:
    calls = []
    for m in _TOOL_CALL_RE.finditer(text):
        try:
            obj = json.loads(m.group(1))
            name = obj.get("name") or obj.get("function", {}).get("name", "")
            args = obj.get("arguments") or obj.get("args") or {}
            if isinstance(args, str):
                try:
                    args = json.loads(args)
                except Exception:
                    args = {}
            if name:
                calls.append({"id": f"inline_{len(calls)}", "name": name, "arguments": json.dumps(args)})
        except Exception:
            pass
    return calls


def _strip_tool_call_text(text: str) -> str:
    """Remove <tool_call>...</tool_call> blocks from visible text."""
    return _TOOL_CALL_RE.sub("", text).strip()


def _prune_working_memory(messages: list[dict]) -> list[dict]:
    """Compacts older tool messages in working memory to prevent TPM blowout and OOM kills.

    Strategy (applied in order):
    1. Keep the system prompt and the first user message intact (task anchor).
    2. Keep the last N complete tool-call exchanges (assistant+tool pairs) at full fidelity.
    3. Truncate all earlier tool outputs aggressively (older file-reads, command outputs etc.).
    4. Cap any single assistant message at MAX_ASSISTANT_CHARS to prevent reasoning blowout.
    5. If the total estimated payload is still above HARD_CAP_CHARS, drop the oldest
       non-system non-anchor messages wholesale until it fits.

    Preserves all roles and tool_call_id pairs so OpenAI / OpenRouter schema validation
    remains strictly valid.
    """
    RECENT_FULL_EXCHANGES = 8    # keep last 8 tool calls at full fidelity (allows parallel multi-file reads/diffs)
    OLDER_TOOL_CAP        = 800  # chars kept for older tool outputs
    MAX_ASSISTANT_CHARS   = 4000 # cap individual assistant messages
    HARD_CAP_CHARS        = 160_000  # ~40k tokens — if total exceeds this, drop old turns

    tool_indices = [i for i, m in enumerate(messages) if m.get("role") == "tool"]
    recent_tool_cutoff = set(tool_indices[-RECENT_FULL_EXCHANGES:]) if tool_indices else set()

    pruned = []
    for i, m in enumerate(messages):
        role = m.get("role", "")

        # Tool messages: cap older ones
        if role == "tool" and i not in recent_tool_cutoff:
            content = m.get("content") or ""
            if len(content) > OLDER_TOOL_CAP:
                m_copy = dict(m)
                m_copy["content"] = content[:OLDER_TOOL_CAP] + "\n... [condensed] ..."
                pruned.append(m_copy)
                continue

        # Assistant messages: cap very long content (long reasoning / text responses)
        elif role == "assistant":
            content = m.get("content") or ""
            if isinstance(content, str) and len(content) > MAX_ASSISTANT_CHARS:
                m_copy = dict(m)
                m_copy["content"] = content[:MAX_ASSISTANT_CHARS] + "\n... [condensed] ..."
                pruned.append(m_copy)
                continue

        pruned.append(m)

    # Hard cap: if total chars still huge, drop oldest non-anchor exchange blocks
    # to avoid breaking tool_calls / tool message pairing, we drop full "blocks":
    # an assistant turn (possibly with tool_calls) + all its subsequent tool results.
    # Anchor = index 0 (system) and index 1 (first user message / task description).
    total = sum(len(str(m.get("content") or "")) for m in pruned)
    if total > HARD_CAP_CHARS and len(pruned) > 6:
        anchor = pruned[:2]
        tail = pruned[2:]
        # Find assistant-turn boundaries and drop whole exchange blocks
        while total > HARD_CAP_CHARS and len(tail) > 4:
            # Identify and drop the first complete exchange (assistant + its tool results)
            drop_end = 1  # always drop at least the first message
            if tail[0].get("role") == "assistant" and tail[0].get("tool_calls"):
                # Drop through all consecutive tool messages that follow
                while drop_end < len(tail) and tail[drop_end].get("role") == "tool":
                    drop_end += 1
            for m in tail[:drop_end]:
                total -= len(str(m.get("content") or ""))
            tail = tail[drop_end:]
        pruned = anchor + tail

    return pruned


# ── Main agentic loop ─────────────────────────────────────────────────────────
async def run_agentic_turn(
    user_message: str,
    history: list[dict],
    backend_fn: Callable[[list[dict]], AsyncIterator[dict]],
    project_context: Optional[str] = None,
    steer_source: Optional[Callable[[], list[str]]] = None,
    spec_enabled: bool = False,
    project_path: Optional[str] = None,
    approve_source: Optional[Callable[[], Optional[str]]] = None,
) -> AsyncIterator[dict]:
    """
    Run the multi-step agentic loop.
    Yields poll-ready dicts (see module docstring for types).

    `steer_source`, if provided, is called at every iteration boundary and must
    return (and clear) any instructions the user injected mid-run via the
    /api/chat/steer route; each is appended to the conversation as a user turn
    and acknowledged with a `steer_ack` event.

    When `spec_enabled` (and `approve_source` is provided), a first phase drafts
    a Markdown plan, emits `spec` + `awaiting_approval`, and BLOCKS until the user
    approves (execute the plan), revises (re-draft with the feedback folded in via
    `steer_source`), or cancels. `project_path` enables the post-completion
    verification gate; `approve_source` returns 'approve'|'revise'|'cancel' or None.
    """
    # Per-request todo list instance
    todo = _TodoList()

    # Build working message history
    working: list[dict] = [{"role": "system", "content": SYSTEM_PROMPT}]
    working.extend(history)

    first_user_content = user_message
    if project_context:
        first_user_content = f"{user_message}\n\n{project_context}"

    # Best-effort durable-memory index so the agent knows what long-term context
    # already exists; full bodies are loaded on demand via read_memory.
    try:
        _mem = await list_memories()
        _topics = ", ".join(
            m.get("topic") for m in (_mem.get("memories") or []) if m.get("topic")
        )
    except Exception:
        _topics = ""
    if _topics:
        first_user_content += (
            f"\n\n[Your durable memories cover: {_topics}. Use read_memory(topic) to "
            "load one, save_memory(topic, content) to record durable facts, and "
            "delete_memory(topic) to drop obsolete ones.]"
        )
    working.append({"role": "user", "content": first_user_content})

    full_response = ""
    task_done = False
    repeated_calls: dict[str, int] = {}

    # ── Spec-driven pre-phase: draft a plan, then block for approval ──
    spec_enabled = spec_enabled and approve_source is not None
    if spec_enabled:
        yield {"type": "spec", "data": {"status": "drafting", "markdown": ""}}
        while True:
            spec_text = ""
            spec_err = None
            spec_messages = working + [{"role": "user", "content": SPEC_DRAFT_INSTRUCTION}]
            async for event in backend_fn(spec_messages):
                if event["type"] == "token":
                    spec_text += event["content"]
                elif event["type"] == "reasoning":
                    yield {"type": "reasoning", "data": {"text": event["content"]}}
                elif event["type"] == "error":
                    spec_err = event["message"]
            if spec_err:
                yield {"type": "error", "data": {"message": spec_err}}
                return
            spec_text = _strip_tool_call_text(spec_text) or "_(the model returned no plan)_"
            yield {"type": "spec", "data": {"status": "ready", "markdown": spec_text}}
            yield {"type": "awaiting_approval", "data": {"question": "Approve this plan, or ask for revisions?"}}

            # Block until the user decides. Emit a heartbeat every few seconds so
            # the client's idle timeout doesn't fire while we're paused.
            decision = None
            waited = 0.0
            while decision is None:
                await asyncio.sleep(0.5)
                waited += 0.5
                if waited >= 5.0:
                    yield {"type": "heartbeat", "data": {}}
                    waited = 0.0
                try:
                    decision = approve_source() if approve_source else None
                except Exception:
                    decision = None

            if decision == "approve":
                # Seed the approved plan into the conversation, then execute it.
                working.append({"role": "assistant", "content": spec_text})
                working.append({
                    "role": "user",
                    "content": (
                        "Plan approved. Now execute it step by step using your tools. "
                        "Follow the checklist, do the verification, and call task_complete "
                        "only when fully done. Do not re-ask for approval."
                    ),
                })
                break
            if decision == "cancel":
                yield {"type": "done", "data": {"content": "Plan cancelled — nothing was executed."}}
                return
            # decision == 'revise': fold the revision notes (via the steering queue)
            # into the conversation and re-draft above.
            notes: list[str] = []
            if steer_source is not None:
                try:
                    notes = steer_source() or []
                except Exception:
                    notes = []
            if notes:
                for n in notes:
                    working.append({"role": "user", "content": f"[Plan revision request] {n}"})
                    yield {"type": "steer_ack", "data": {"text": n}}
            else:
                working.append({"role": "user", "content": "[Plan revision request] Please refine the plan."})
            yield {"type": "spec", "data": {"status": "drafting", "markdown": ""}}

    # ── Verification gate state (runs after the model claims completion) ──
    verify_cmd = _detect_verify_command(project_path)
    verified_ok = False
    fix_round = 0

    iteration = 0
    budget = float("inf") if MAX_ITERATIONS is None else float(MAX_ITERATIONS)
    # Persistent flag: set True the first time any tool call is dispatched so the
    # "no tool calls" branch can correctly distinguish a pure Q&A turn (never called
    # any tools) from an agentic turn where the model forgot to call task_complete.
    # Covers both native tool_calls format AND inline-XML tool calls (which are
    # committed to `working` as plain assistant content, not as tool_calls messages).
    had_tool_use = False
    while iteration < budget:
        if task_done:
            break

        # Drain any steering instructions the user injected since the last boundary
        if steer_source is not None:
            try:
                steers = steer_source() or []
            except Exception:
                steers = []
            for s in steers:
                working.append({"role": "user", "content": f"[User steering] {s}"})
                yield {"type": "steer_ack", "data": {"text": s}}
                if budget != float("inf"):
                    budget += 1

        # ── LLM call ─────────────────────────────────────────────────────────
        assistant_text = ""
        pending_calls: list[dict] = []
        in_thought_tag = False

        async for event in backend_fn(_prune_working_memory(working)):
            if event["type"] == "token":
                token = event["content"]
                
                # Intercept inline <thought> or <thinking> tags from models that output thinking in text
                lower_token = token.lower()
                if not in_thought_tag:
                    if "<thought>" in lower_token or "<thinking>" in lower_token:
                        in_thought_tag = True
                        parts = re.split(r"<thought>|<thinking>", token, flags=re.IGNORECASE, maxsplit=1)
                        if parts[0]:
                            assistant_text += parts[0]
                            yield {"type": "token", "data": parts[0]}
                        if len(parts) > 1 and parts[1]:
                            yield {"type": "reasoning", "data": {"text": parts[1]}}
                        continue
                else:
                    if "</thought>" in lower_token or "</thinking>" in lower_token:
                        in_thought_tag = False
                        parts = re.split(r"</thought>|</thinking>", token, flags=re.IGNORECASE, maxsplit=1)
                        if parts[0]:
                            yield {"type": "reasoning", "data": {"text": parts[0]}}
                        if len(parts) > 1 and parts[1]:
                            assistant_text += parts[1]
                            yield {"type": "token", "data": parts[1]}
                        continue
                    else:
                        yield {"type": "reasoning", "data": {"text": token}}
                        continue

                assistant_text += token
                # Suppress tool_call XML from visible stream
                open_idx = assistant_text.find("<tool_call>")
                visible = assistant_text[:open_idx].rstrip() if open_idx >= 0 else assistant_text
                if visible != full_response:
                    full_response = visible
                    yield {"type": "token", "data": token}

            elif event["type"] == "tool_calls":
                pending_calls = event["calls"]

            elif event["type"] == "reasoning":
                yield {"type": "reasoning", "data": {"text": event["content"]}}

            elif event["type"] == "error":
                yield {"type": "error", "data": {"message": event["message"]}}
                return

        # Also check for inline <tool_call> XML in text
        inline_calls = _parse_inline_calls(assistant_text)
        all_calls = pending_calls + inline_calls

        # Deduplicate
        seen = set()
        unique_calls = []
        for c in all_calls:
            sig = f"{c['name']}:{c['arguments']}"
            if sig not in seen:
                seen.add(sig)
                unique_calls.append(c)

        # Commit assistant turn to history
        if unique_calls:
            working.append({
                "role": "assistant",
                "content": _strip_tool_call_text(assistant_text) or None,
                "tool_calls": [
                    {
                        "id": c["id"],
                        "type": "function",
                        "function": {"name": c["name"], "arguments": c["arguments"]},
                    }
                    for c in unique_calls
                ],
            })
        else:
            working.append({"role": "assistant", "content": assistant_text})

        if not unique_calls:
            # If this is a conversational exchange (no prior tool use and no pending tasks)
            # treat it as a final answer.
            if not had_tool_use:
                had_tool_use = any(
                    (m.get("role") == "assistant" and m.get("tool_calls")) or
                    m.get("role") == "tool"
                    for m in working
                )
            if not had_tool_use and not todo.has_pending():
                # Pure Q&A turn — no tools were ever called and no tasks pending, fine to end here
                full_response = _strip_tool_call_text(assistant_text)
                break

            # Agentic turn that responded with text without calling tools or task_complete.
            # Instead of injecting a synthetic 'user' message (which breaks the model's
            # train of thought and feels like a human interruption), guide the agent
            # via a system instruction so its internal processes continue seamlessly.
            full_response = _strip_tool_call_text(assistant_text)
            todo_status = todo.format() if todo.tasks else ""
            nudge = (
                "[Environment: Autonomous execution active. "
                "If the task requires inspecting or modifying files, invoke the required tools. "
                "If all planned work is finished and verified, invoke task_complete(summary=...) to finalize.]"
            )
            if todo_status:
                nudge += f"\n\nCurrent todo status:\n{todo_status}"

            working.append({"role": "system", "content": nudge})
            iteration += 1
            continue

        # ── Execute tools ─────────────────────────────────────────────────────
        tool_messages: list[dict] = []
        had_tool_use = True  # proactively set — tools are being dispatched this iteration

        for call in unique_calls:
            name = call["name"]
            try:
                args_raw = call.get("arguments", "{}")
                args = json.loads(args_raw) if isinstance(args_raw, str) else args_raw
            except json.JSONDecodeError:
                args = {}

            # Repeat-call guard
            sig = f"{name}:{json.dumps(args, sort_keys=True)}"
            repeat_count = repeated_calls.get(sig, 0) + 1
            repeated_calls[sig] = repeat_count
            if repeat_count > 3:
                err_content = f"Tool '{name}' was called {repeat_count} times with the same args and failed to make progress. Try a different approach or call task_complete with the limitation."
                yield {"type": "tool_error", "data": {"id": call["id"], "name": name, "error": err_content}}
                tool_messages.append({
                    "role": "tool",
                    "tool_call_id": call["id"],
                    "name": name,
                    "content": err_content,
                })
                if repeat_count >= 5:
                    task_done = True
                    full_response = f"Stopped: '{name}' was called repeatedly with the same arguments. Please verify the path/permissions and retry."
                continue

            # Handle todo list tools internally (not dispatched to tools.py)
            if name == "todo_add":
                tasks_list = args.get("tasks") or ([args["task"]] if "task" in args else [])
                ids = todo.add(tasks_list)
                result = {"added": ids, "list": todo.format()}
                yield {"type": "tool_start", "data": {"id": call["id"], "name": name, "arguments": args}}
                yield {"type": "tool_result", "data": {"id": call["id"], "name": name, "result": result}}
                tool_messages.append({
                    "role": "tool",
                    "tool_call_id": call["id"],
                    "name": name,
                    "content": json.dumps(result),
                })
                continue

            elif name == "todo_start":
                ok = todo.start(int(args.get("task_id", 0)))
                result = {"ok": ok, "list": todo.format()}
                yield {"type": "tool_start", "data": {"id": call["id"], "name": name, "arguments": args}}
                yield {"type": "tool_result", "data": {"id": call["id"], "name": name, "result": result}}
                tool_messages.append({
                    "role": "tool",
                    "tool_call_id": call["id"],
                    "name": name,
                    "content": json.dumps(result),
                })
                continue

            elif name == "todo_done":
                ok = todo.done(int(args.get("task_id", 0)))
                result = {"ok": ok, "list": todo.format()}
                yield {"type": "tool_start", "data": {"id": call["id"], "name": name, "arguments": args}}
                yield {"type": "tool_result", "data": {"id": call["id"], "name": name, "result": result}}
                tool_messages.append({
                    "role": "tool",
                    "tool_call_id": call["id"],
                    "name": name,
                    "content": json.dumps(result),
                })
                continue

            elif name == "todo_skip":
                ok = todo.skip(int(args.get("task_id", 0)), args.get("reason", ""))
                result = {"ok": ok, "list": todo.format()}
                yield {"type": "tool_start", "data": {"id": call["id"], "name": name, "arguments": args}}
                yield {"type": "tool_result", "data": {"id": call["id"], "name": name, "result": result}}
                tool_messages.append({
                    "role": "tool",
                    "tool_call_id": call["id"],
                    "name": name,
                    "content": json.dumps(result),
                })
                continue

            elif name == "todo_list":
                result = {"list": todo.format()}
                yield {"type": "tool_start", "data": {"id": call["id"], "name": name, "arguments": args}}
                yield {"type": "tool_result", "data": {"id": call["id"], "name": name, "result": result}}
                tool_messages.append({
                    "role": "tool",
                    "tool_call_id": call["id"],
                    "name": name,
                    "content": json.dumps(result),
                })
                continue

            elif name == "suggest_options":
                mode = args.get("mode", "next-step")
                options = args.get("options") or []
                questions = args.get("questions") or []
                question = args.get("question", "")
                result = {"ok": True, "mode": mode, "options": options, "questions": questions}
                yield {"type": "tool_start", "data": {"id": call["id"], "name": name, "arguments": args}}
                yield {"type": "suggestions", "data": {"mode": mode, "question": question, "options": options, "questions": questions}}
                yield {"type": "tool_result", "data": {"id": call["id"], "name": name, "result": result}}
                tool_messages.append({
                    "role": "tool",
                    "tool_call_id": call["id"],
                    "name": name,
                    "content": json.dumps(result),
                })
                # A multi-question form is always a pause; a single-row clarify
                # pauses too. next-step chips stay advisory (turn continues).
                if mode == "clarify" or questions:
                    task_done = True
                    full_response = question or "Answer the questions above to continue."
                continue

            # All other tools dispatched to tools.py
            yield {"type": "tool_start", "data": {"id": call["id"], "name": name, "arguments": args}}

            try:
                result = await dispatch(name, args)
                result_str = json.dumps(result, ensure_ascii=False) if not isinstance(result, str) else result
                yield {"type": "tool_result", "data": {"id": call["id"], "name": name, "result": result}}
                TOOL_RESULT_CAP = 48_000
                if len(result_str) > TOOL_RESULT_CAP:
                    result_content = (
                        result_str[:TOOL_RESULT_CAP]
                        + f"\n\n[... tool output truncated at {TOOL_RESULT_CAP} of {len(result_str)} chars ...]"
                    )
                else:
                    result_content = result_str
                tool_messages.append({
                    "role": "tool",
                    "tool_call_id": call["id"],
                    "name": name,
                    "content": result_content,
                })
                if name == "task_complete":
                    task_done = True
                    full_response = args.get("summary", "Task completed.")
            except Exception as exc:
                err_msg = str(exc)
                yield {"type": "tool_error", "data": {"id": call["id"], "name": name, "error": err_msg}}
                tool_messages.append({
                    "role": "tool",
                    "tool_call_id": call["id"],
                    "name": name,
                    "content": f"Tool error: {err_msg}",
                })

        working.extend(tool_messages)

        # ── Verification gate: once the model claims completion, actually run the
        #    project's build/test and feed failures back for an iterative fix. ──
        if task_done and verify_cmd and not verified_ok:
            yield {"type": "verification", "data": {"command": verify_cmd, "status": "running", "exitCode": None, "output": "", "passed": None}}
            vres = await _run_verify(verify_cmd, project_path)
            exit_code = vres.get("exitCode", -1)
            output = vres.get("output", "")
            passed = (exit_code == 0)
            yield {"type": "verification", "data": {"command": verify_cmd, "status": "complete", "exitCode": exit_code, "output": output, "passed": passed}}
            if passed:
                verified_ok = True
            elif fix_round < MAX_FIX_ROUNDS:
                fix_round += 1
                task_done = False
                budget += 1
                working.append({
                    "role": "user",
                    "content": (
                        f"Verification FAILED — `{verify_cmd}` exited {exit_code}.\n"
                        f"--- output (tail) ---\n{output}\n"
                        f"Fix the remaining issues, re-verify locally if you can, then call "
                        f"task_complete again. (fix attempt {fix_round}/{MAX_FIX_ROUNDS})"
                    ),
                })
                iteration += 1
                continue
            else:
                full_response = (full_response or "") + (
                    f"\n\n⚠️ Verification still failing after {MAX_FIX_ROUNDS} fix attempts — "
                    f"stopping for your review (`{verify_cmd}` exited {exit_code})."
                )

        if not task_done:
            # Provide todo status in a system nudge so the model stays on track
            # without simulating a human user interruption.
            todo_status = todo.format() if todo.tasks else ""
            continue_msg = "[Environment: Continue the task with the next tool call(s). Call task_complete only when it is fully done and verified.]"
            if todo_status:
                continue_msg += f"\n\nCurrent todo list:\n{todo_status}"
            working.append({
                "role": "system",
                "content": continue_msg,
            })

        iteration += 1

    if not task_done and budget != float("inf") and iteration >= budget:
        full_response = (full_response or "") + "\n\n⚠️ Step budget reached. Reply 'continue' to keep going."

    yield {"type": "done", "data": {"content": full_response}}
