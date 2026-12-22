#!/usr/bin/env python3
"""
gh-auth-login.py — pty driver for the HyprCandy GitHub device-flow login.

Runs `gh auth login --web` on a real pseudo-TTY (so gh's interactive prompt
works) while we sit in the middle and:
  * strip ANSI/OSC escapes before anything reaches the terminal (no garbled
    colour-query / cursor-report bytes on screen),
  * auto-answer the "Press Enter to open …" prompt and relabel it,
  * mirror the one-time code to a notify-send notification and the clipboard
    (plus a runtime state file kept for debugging).
The browser itself is launched by gh through $BROWSER (a detached, silent
xdg-open wrapper created by gh-auth-login.sh), so gh never waits on it.
"""
import os
import pty
import re
import select
import shutil
import subprocess
import sys

STATE = os.environ.get("XDG_RUNTIME_DIR", "/tmp")
CODE_FILE = os.path.join(STATE, "hyprcandy-gh-login-code")
LOG_FILE = os.path.join(STATE, "hyprcandy-gh-login.log")

ANSI = re.compile(
    rb"\x1b\[[0-9;?]*[a-zA-Z]"          # CSI
    rb"|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)"  # OSC (BEL or ST terminated)
    rb"|\x1b[=>78]"                      # single-char escapes
    rb"|\x1b\[\?[0-9]+[hl]"
)
CODE_RE = re.compile(rb"[A-Z0-9]{4}-[A-Z0-9]{4}")
PROMPT = "Press Enter to open"
RELABEL = "Paste the code in the browser tab and authorize your device"
CRED_PROMPT = "How would you like to proceed?"
CRED_START = "This login requests an expiring token"
CRED_RELABEL = "Git credential helper configured automatically — continuing sign-in"


def publish(code: str):
    try:
        with open(CODE_FILE, "w") as f:
            f.write(code)
    except OSError:
        pass
    if shutil.which("notify-send"):
        subprocess.run(
            ["notify-send", "-a", "GitHub", "GitHub login code",
             "One-time code: %s — enter it on github.com/login/device" % code],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
    if shutil.which("wl-copy"):
        subprocess.run(["wl-copy", code],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def main():
    for f in (CODE_FILE, LOG_FILE):
        try:
            os.remove(f)
        except OSError:
            pass

    env = dict(os.environ)
    # Plain output: stops gh/survey from emitting colour queries whose
    # terminal responses would otherwise leak into the visible stream.
    env["TERM"] = "dumb"
    env["NO_COLOR"] = "1"
    env["CLICOLOR"] = "0"
    env["FORCE_COLOR"] = "0"

    master, slave = pty.openpty()
    proc = subprocess.Popen(
        ["gh", "auth", "login", "--hostname", "github.com",
         "--git-protocol", "https", "--web"],
        stdin=slave, stdout=slave, stderr=slave,
        env=env, close_fds=True,
    )
    os.close(slave)

    log = open(LOG_FILE, "wb")
    pending = ""
    sent_enter = False
    sent_cred = False
    cred_hide = False
    seen_code = None

    def emit(text):
        sys.stdout.write(text)
        sys.stdout.flush()

    def survey_filter(line):
        # Hide the expiring-token credential-helper survey (warning + question +
        # option list) from the foreground: it is auto-answered, and leaving its
        # text on screen confuses users when the next step appears. Drop from the
        # warning/question through the last option ("Cancel"); resume at the next
        # real step (one-time code / Press-Enter).
        nonlocal cred_hide
        if cred_hide:
            s = line.strip()
            if s.startswith("Cancel"):
                cred_hide = False
                return None
            if CODE_RE.search(line.encode("utf-8", errors="replace")) or PROMPT in line:
                cred_hide = False
                return line
            return None
        if CRED_START in line or CRED_PROMPT in line:
            cred_hide = True
            emit(CRED_RELABEL + "\n")
            return None
        return line

    while True:
        r, _, _ = select.select([master], [], [], 0.2)
        if master in r:
            try:
                data = os.read(master, 65536)
            except OSError:
                data = b""
            if not data:
                break
            log.write(data)
            log.flush()
            clean = ANSI.sub(b"", data).decode("utf-8", errors="replace")
            m = CODE_RE.search(clean.encode("utf-8", errors="replace"))
            if m:
                code = m.group().decode()
                if code != seen_code:
                    seen_code = code
                    publish(code)
            pending += clean
            if not sent_enter and PROMPT in pending:
                sent_enter = True
                # Drop gh's own prompt line and show our instruction instead.
                idx = pending.index(PROMPT)
                pending = pending[:idx]
                emit(RELABEL + "\n")
                try:
                    os.write(master, b"\n")
                except OSError:
                    pass
            if not sent_cred and CRED_PROMPT in pending:
                sent_cred = True
                # Expiring-token credential-helper survey: arrow keys don't work
                # through this pty, so confirm the highlighted recommended entry
                # ("Set up gh as your Git credential helper"). Normally skipped
                # entirely because gh-auth-login.sh runs `gh auth setup-git` first.
                try:
                    os.write(master, b"\n")
                except OSError:
                    pass
            # Flush complete lines; keep any partial tail buffered.
            while "\n" in pending:
                line, pending = pending.split("\n", 1)
                out = survey_filter(line)
                if out is not None:
                    emit(out + "\n")
        if proc.poll() is not None:
            # Drain whatever is left in the pty buffer.
            while True:
                r, _, _ = select.select([master], [], [], 0.1)
                if master not in r:
                    break
                try:
                    data = os.read(master, 65536)
                except OSError:
                    break
                if not data:
                    break
                log.write(data)
                pending += ANSI.sub(b"", data).decode("utf-8", errors="replace")
                while "\n" in pending:
                    line, pending = pending.split("\n", 1)
                    out = survey_filter(line)
                    if out is not None:
                        emit(out + "\n")
            break

    if pending:
        out = survey_filter(pending)
        if out is not None:
            emit(out)
    log.close()
    try:
        os.close(master)
    except OSError:
        pass
    proc.wait()
    for f in (CODE_FILE, LOG_FILE):
        try:
            os.remove(f)
        except OSError:
            pass
    return proc.returncode


if __name__ == "__main__":
    sys.exit(main())