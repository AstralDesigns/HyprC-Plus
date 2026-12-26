#!/usr/bin/env bash
# gh auth login wrapper for HyprCandy Control Center.
#  - forces the universal default browser (xdg-open), launched detached and
#    silent so gh never waits on the browser window and its stderr never
#    reaches the terminal;
#  - delegates the interactive device flow to gh-auth-login.py (a pty driver)
#    which auto-answers the "Press Enter" prompt, relabels it, and mirrors the
#    one-time code to a notify-send notification + clipboard + CC state file.

STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
BR_WRAP="$STATE_DIR/hyprcandy-gh-browser.sh"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

cat > "$BR_WRAP" <<'EOF'
#!/usr/bin/env bash
( xdg-open "$1" >/dev/null 2>&1 & ) >/dev/null 2>&1
EOF
chmod +x "$BR_WRAP"
export BROWSER="$BR_WRAP"

cleanup() { rm -f "$BR_WRAP"; }
trap cleanup EXIT INT TERM HUP

# Make gh the Git credential helper for github.com BEFORE the device flow so
# gh's expiring-token "set up credential helper?" survey (which the pty driver
# cannot arrow-navigate) never appears — the same state hosts where login works
# out of the box already have. Idempotent; harmless if git is absent.
gh auth setup-git >/dev/null 2>&1 || true

python3 "$SCRIPT_DIR/gh-auth-login.py"

# Sync global ~/.gitconfig [user] name/email to the newly active gh account.
python3 "$SCRIPT_DIR/git-config.py" sync-gh >/dev/null 2>&1 || true

# First-login path (launched straight from the CC, not from inside the account
# manager): stay in the interactive manager afterwards so the terminal behaves
# like the additional-account flow (press 5 to exit) instead of auto-closing.
# The browser is deliberately left open for the user.
if [ -z "${GH_AUTH_IN_MENU:-}" ]; then
    "$SCRIPT_DIR/gh-auth-menu.sh"
fi