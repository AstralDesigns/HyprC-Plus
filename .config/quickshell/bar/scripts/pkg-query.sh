#!/usr/bin/env bash
# ── pkg-query.sh ─────────────────────────────────────────────────────────────
# Read-only package listing / search for the launcher Packages tab.
# "installed" emits one JSON array; "search" streams one NDJSON array per backend
# as it finishes (native -> aur -> flatpak) so local hits paint before the
# network ones. Record shape:
#   [{name,version,source,description,repo,installed,icon,size}, ...]
#   source: "native" | "aur" | "flatpak"
#   size:   human-readable install size (native/flatpak) or download size (repo
#           search); "" when the backend can't supply one (e.g. live-AUR hits)
#
#   pkg-query.sh installed        -> explicit native pkgs + installed flatpak apps
#   pkg-query.sh search <query>   -> merged native + AUR + Flathub matches
#
# <query> is matched naturally: package names separate words with '-', '_' or '.'
# ('qoder-ide-bin'), so typing them spaced ('qoder ide bin') - or run together -
# finds the same row. See "natural query matching" below.
#
# Backends are auto-detected and silently skipped when their binary is absent,
# so the tab degrades to whatever the OS actually has. Never requires privilege.
# The heavy lifting (tool-output parsing + JSON escaping) is done in python3.
set -u
exec python3 - "$@" <<'PY'
import sys, json, shutil, re, subprocess
import threading

mode  = sys.argv[1] if len(sys.argv) > 1 else "installed"
query = sys.argv[2] if len(sys.argv) > 2 else ""

HAVE_PACMAN  = shutil.which("pacman") is not None
AUR_HELPER   = "paru" if shutil.which("paru") else ("yay" if shutil.which("yay") else None)
HAVE_FLATPAK = shutil.which("flatpak") is not None
HAVE_EXPAC   = shutil.which("expac") is not None
PER_SOURCE = 150      # search: cap each backend so none is starved by another
INSTALLED_LIMIT = 6000  # installed view: effectively all (ListView virtualises)


def run(cmd, timeout=25):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return p.stdout or ""
    except Exception:
        return ""


def human_size(nbytes):
    """Bytes -> '6.45 MiB' (1024-based, matching expac -H M). '' on bad input."""
    try:
        n = float(nbytes)
    except Exception:
        return ""
    if n < 0:
        return ""
    for unit in ("B", "KiB", "MiB", "GiB", "TiB", "PiB"):
        if n < 1024.0 or unit == "PiB":
            return f"{int(n)} B" if unit == "B" else f"{n:.2f} {unit}"
        n /= 1024.0
    return ""


def flatpak_size(v):
    """flatpak's size column is bytes; humanise it, pass anything else through."""
    v = (v or "").strip()
    return human_size(v) if v.isdigit() else v


# ── natural query matching ───────────────────────────────────────────────
# A query is split on the separators people type and the ones package names use,
# then EVERY token must hit the same record:
#   token in name  OR  in the name with its separators stripped  OR  in desc
# So "qoder ide bin", "qoder-ide-bin" and "qoderidebin" all match qoder-ide-bin,
# while a single-token query keeps the original plain substring behaviour.
# '+' is deliberately NOT a separator (a query like "c++" would otherwise decay
# into "c" and match the whole database).
SEP_RE = re.compile(r"[-_.\s]+")


def q_tokens(q):
    return [t for t in SEP_RE.split((q or "").strip().lower()) if t]


def q_match(toks, name, desc):
    """AND-match of every query token against one record. No tokens -> match all."""
    if not toks:
        return True
    n = (name or "").lower()
    nc = SEP_RE.sub("", n)
    d = (desc or "").lower()
    for t in toks:
        if t not in n and t not in nc and t not in d:
            return False
    return True


def q_rank(toks, name, desc):
    """Coarse relevance so the per-backend cap keeps the useful rows:
    0 = every token hits the name, 1 = the name starts with the first token,
    2 = some token hits the name, 3 = description-only match."""
    if not toks:
        return 2
    n = (name or "").lower()
    nc = SEP_RE.sub("", n)
    if all(t in n or t in nc for t in toks):
        return 0
    if n.startswith(toks[0]) or nc.startswith(SEP_RE.sub("", toks[0])):
        return 1
    for t in toks:
        if t in n or t in nc:
            return 2
    return 3


def q_sort(toks, recs):
    """Relevance order before the cap (rank, then the more canonical shorter name,
    then name); the UI applies its own sort on top."""
    return sorted(recs, key=lambda r: (q_rank(toks, r.get("name"), r.get("description")),
                                       len(SEP_RE.sub("", str(r.get("name", "")).lower())),
                                       str(r.get("name", "")).lower()))


def q_regex(q):
    """pacman -Ss takes a regex, so let any run of characters stand between the
    tokens: 'qoder ide bin' -> 'qoder.*ide.*bin', which also covers the hyphenated
    name. Tokens are escaped first so a literal '.' in a query stays literal."""
    toks = q_tokens(q)
    return ".*".join(re.escape(t) for t in toks) if toks else q


def installed_size_map():
    """name -> installed size (human) for the local DB via expac %m. {} if absent.
    One subprocess over the whole DB, run only during the (persisted) installed
    scan, so it costs nothing per keystroke."""
    m = {}
    if not HAVE_EXPAC:
        return m
    for line in run(["expac", "-H", "M", "%m\t%n"]).splitlines():
        cols = line.split("\t")
        if len(cols) == 2:
            sz = cols[0].strip()
            if sz and sz != "(null)":
                m[cols[1].strip()] = sz
    return m


# ── installed sets ───────────────────────────────────────────────────────────
# The browsable `installed` view is explicit-only (pacman -Qe): the packages
# you directly asked for, not their pulled-in dependencies. A separate, broader
# name set (pacman -Qq) is used ONLY to flag search rows as installed, so a
# dependency-installed package (e.g. faugus-launcher via a meta-package) reads
# truthfully instead of "available".
def native_installed():
    recs = []
    if not HAVE_PACMAN:
        return recs
    sizes = installed_size_map()
    # pacman -Qe -> "name version  description"
    for line in run(["pacman", "-Qe"]).splitlines():
        m = re.match(r"^(\S+)\s+(\S+)\s*(.*)$", line)
        if not m:
            continue
        name, ver, desc = m.group(1), m.group(2), m.group(3).strip()
        recs.append({"name": name, "version": ver, "source": "native",
                     "description": desc, "repo": "", "installed": True,
                     "icon": "", "size": sizes.get(name, "")})
    return recs


def all_installed_names():
    names = set()
    if not HAVE_PACMAN:
        return names
    for line in run(["pacman", "-Qq"]).splitlines():
        n = line.strip()
        if n:
            names.add(n)
    return names


def flatpak_installed():
    recs, ids = [], set()
    if not HAVE_FLATPAK:
        return recs, ids
    out = run(["flatpak", "list", "--app",
               "--columns=name,application,version,description,size"])
    for line in out.splitlines():
        cols = line.split("\t")
        if len(cols) < 2:
            continue
        name, appid = cols[0].strip(), cols[1].strip()
        ver = cols[2].strip() if len(cols) > 2 else ""
        desc = cols[3].strip() if len(cols) > 3 else ""
        size = flatpak_size(cols[4]) if len(cols) > 4 else ""
        if not appid:
            continue
        ids.add(appid)
        recs.append({"name": name or appid, "version": ver, "source": "flatpak",
                     "description": desc, "repo": "flathub", "installed": True,
                     "icon": appid, "size": size})
    return recs, ids


# ── search parser ────────────────────────────────────────────────────────────
# Native and live-AUR are searched as two independent backends so the local
# results are never gated behind the AUR network round-trip:
#   • search_native -> one expac -S pass over the sync DBs (repos + Chaotic-Aur;
#                       on-disk, ~1s) giving name/version/size/desc in one read
#   • search_aur    -> paru/yay -Ss --aur (live AUR only; network, streamed later)
# search_aur parses paru's "repo/name version [flags]" + indented-description
# blocks via parse_search; search_native filters expac's TSV with the natural
# token matcher above and de-dupes by name.
# A package present in both (e.g. brave-bin in Chaotic-Aur AND the AUR) is
# de-duped by name in the UI, keeping the native/binary row.
def parse_search(out, inst_names, force_source):
    """Parse a `-Ss` block: "repo/name version [flags]" then an indented
    description. force_source tags every record ("native"/"aur"); None keeps the
    repo-prefix heuristic. Shared by the native and AUR search paths."""
    recs, cur = [], None
    for line in out.splitlines():
        m = re.match(r"^(\S+)/(\S+)\s+(\S+)\s*(.*)$", line)
        if m:
            if cur:
                recs.append(cur)
            repo, name, ver, rest = m.groups()
            cur = {"name": name, "version": ver,
                   "source": force_source or ("aur" if repo == "aur" else "native"),
                   "description": "", "repo": repo,
                   "installed": ("installed" in rest) or (name in inst_names),
                   "icon": "", "size": ""}
        elif cur is not None and line.strip():
            cur["description"] = (cur["description"] + " " + line.strip()).strip()
    if cur:
        recs.append(cur)
    return recs


def search_native(q, inst_names):
    """Repo + Chaotic-Aur matches from a SINGLE expac -S pass over the on-disk sync
    DBs (no network): name/version/download-size/description arrive together, so
    sizes cost no extra DB parse and native leads the stream. Live AUR is NOT
    searched here. Falls back to pacman -Ss (no sizes) when expac is unavailable."""
    if not q:
        return []
    if HAVE_EXPAC:
        toks = q_tokens(q)
        recs, seen = [], set()
        for line in run(["expac", "-S", "-H", "M", "%n\t%v\t%k\t%d"]).splitlines():
            cols = line.split("\t")
            if len(cols) < 4:
                continue
            name, ver, size, desc = cols[0], cols[1], cols[2], cols[3]
            if name in seen:            # same pkg in >1 sync repo -> keep first hit
                continue
            if not q_match(toks, name, desc):
                continue
            seen.add(name)
            recs.append({"name": name, "version": ver, "source": "native",
                         "description": desc, "repo": "",
                         "installed": name in inst_names,
                         "icon": "", "size": size})
        return q_sort(toks, recs)
    if HAVE_PACMAN:
        # pacman's own search is a regex, so space the tokens out with '.*' rather
        # than sending the raw phrase (which would only match a literal "a b").
        return parse_search(run(["pacman", "-Ss", q_regex(q)]), inst_names, "native")
    return []


def search_aur(q, inst_names):
    """Live-AUR matches only (paru/yay --aur), streamed as its own backend so it
    never blocks the native results. No sizes: AUR isn't in the sync DB.
    The AUR side matches literally, so a spaced query against a hyphenated name
    comes back empty; retry once on the most selective token and let q_match keep
    precision. Costs an extra round-trip only when we would have shown nothing."""
    if not q or not AUR_HELPER:
        return []
    toks = q_tokens(q)

    def ask(term):
        recs = parse_search(run([AUR_HELPER, "-Ss", "--aur", term]), inst_names, "aur")
        return [r for r in recs if q_match(toks, r["name"], r["description"])]

    recs = ask(q)
    if not recs and len(toks) > 1:
        recs = ask(max(toks, key=len))
    return q_sort(toks, recs)


def search_flatpak(q, fp_ids):
    recs = []
    if not HAVE_FLATPAK or not q:
        return recs
    # flatpak's search is already word-based (it also matches app keywords and
    # desktop names our token filter would not see), so pass the query through
    # unfiltered instead of re-applying q_match.
    out = run(["flatpak", "search", "--columns=name,application,description,version", q])
    for line in out.splitlines():
        cols = line.split("\t")
        if len(cols) < 2:
            continue
        name, appid = cols[0].strip(), cols[1].strip()
        desc = cols[2].strip() if len(cols) > 2 else ""
        ver = cols[3].strip() if len(cols) > 3 else ""
        if not appid or appid.lower() == "application":  # skip header row
            continue
        recs.append({"name": name or appid, "version": ver, "source": "flatpak",
                     "description": desc, "repo": "flathub",
                     "installed": appid in fp_ids, "icon": appid, "size": ""})
    return recs


def main():
    f_inst, f_ids = flatpak_installed()

    if mode == "installed":
        # Explicit view: pacman -Qe already lists installed AUR packages too
        # (they live in the same local DB). Single JSON array (PackagesIndex).
        out = (native_installed() + f_inst)[:INSTALLED_LIMIT]
        sys.stdout.write(json.dumps(out))
        return

    # Search: stream one NDJSON line per backend as it completes. native (pacman
    # -Ss: repos + Chaotic-Aur, a local DB read) lands almost instantly; live-AUR
    # (paru/yay --aur) and Flathub follow over the network. Each line is a JSON
    # array; the reader merges, de-dupes (by name, native wins) and sorts. All
    # three run concurrently so total latency is max(...), not the sum.
    inst_names = all_installed_names()
    write_lock = threading.Lock()

    def emit(recs):
        if not recs:
            return
        with write_lock:
            sys.stdout.write(json.dumps(recs) + "\n")
            sys.stdout.flush()

    def native_task():
        emit(search_native(query, inst_names)[:PER_SOURCE])

    def aur_task():
        emit(search_aur(query, inst_names)[:PER_SOURCE])

    def fp_task():
        emit(search_flatpak(query, f_ids)[:PER_SOURCE])

    threads = [threading.Thread(target=t) for t in (native_task, aur_task, fp_task)]
    for th in threads:
        th.start()
    for th in threads:
        th.join()


main()
PY
