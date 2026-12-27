#!/usr/bin/env python3
"""
icon-theme-resolve.py — fast batch icon resolver for a specific XDG icon theme.

Usage:
    python3 icon-theme-resolve.py <theme-name> < names.txt

Outputs one line per input name:
    <name>\t<absolute-path-or-empty>

Walks the requested theme (plus Inherits= parents and hicolor/pixmaps fallback)
directly on disk so Quickshell processes can switch icon themes live without
relying on Qt's boot-time QIcon::themeName() cache or tearing down windows.
"""
import os
import sys
from collections import deque

HOME = os.path.expanduser("~")
ICON_BASES = [
    os.path.join(HOME, ".local", "share", "icons"),
    os.path.join(HOME, ".icons"),
    "/usr/local/share/icons",
    "/usr/share/icons",
]
PIXMAP_BASES = [
    os.path.join(HOME, ".local", "share", "pixmaps"),
    "/usr/local/share/pixmaps",
    "/usr/share/pixmaps",
]
EXTS = (".svg", ".png", ".xpm", ".ico")
PREFERRED_CATS = ("apps", "places", "devices", "mimetypes", "categories", "status", "actions", "panel", "emblems")


def _find_theme_dirs(theme: str) -> list[str]:
    dirs = []
    for base in ICON_BASES:
        d = os.path.join(base, theme)
        if os.path.isdir(d):
            dirs.append(d)
    return dirs


def _read_inherits(theme_dir: str) -> list[str]:
    idx = os.path.join(theme_dir, "index.theme")
    if not os.path.isfile(idx):
        return []
    inherits = []
    try:
        with open(idx, "r", encoding="utf-8", errors="replace") as f:
            in_main = False
            for line in f:
                s = line.strip()
                if s == "[Icon Theme]":
                    in_main = True
                elif s.startswith("["):
                    in_main = False
                elif in_main and s.startswith("Inherits="):
                    val = s.split("=", 1)[1]
                    for part in val.split(","):
                        p = part.strip()
                        if p:
                            inherits.append(p)
    except OSError:
        pass
    return inherits


def _theme_chain(root_theme: str) -> list[str]:
    seen = set()
    chain = []
    q = deque([root_theme]) if root_theme else deque()
    while q:
        t = q.popleft()
        if not t or t in seen:
            continue
        seen.add(t)
        tdirs = _find_theme_dirs(t)
        if not tdirs:
            continue
        chain.append(t)
        for td in tdirs:
            for parent in _read_inherits(td):
                if parent not in seen:
                    q.append(parent)
    if "hicolor" not in seen:
        chain.append("hicolor")
    return chain


def _size_score(subdir: str) -> int:
    # Prefer scalable or crisp 48-128px icons over tiny 16px ones
    s = subdir.lower()
    if "scalable" in s:
        return 100
    for sz, score in (("128", 95), ("96", 90), ("64", 88), ("48", 85), ("256", 82), ("32", 70), ("24", 60), ("22", 55), ("16", 40)):
        if s.startswith(sz + "x") or s.startswith(sz + "/") or f"/{sz}" in s or s == sz:
            return score
    return 50


def _cat_score(subdir: str) -> int:
    parts = subdir.lower().replace("\\", "/").split("/")
    for idx, cat in enumerate(PREFERRED_CATS):
        if cat in parts:
            return len(PREFERRED_CATS) - idx
    return 0


def _ext_score(ext: str) -> int:
    return {".svg": 4, ".png": 3, ".ico": 2, ".xpm": 1}.get(ext, 0)


def build_index(root_theme: str, wanted: set[str]) -> dict[str, str]:
    found: dict[str, tuple[tuple[int, int, int, int], str]] = {}
    if not wanted:
        return {}
    wanted_lower = {w.lower(): w for w in wanted}
    chain = _theme_chain(root_theme)

    for theme_idx, theme in enumerate(chain):
        # Stop scanning lower-priority themes once every icon has been matched
        if len(found) == len(wanted):
            break
        theme_prio = len(chain) - theme_idx
        for tdir in _find_theme_dirs(theme):
            for dirpath, _dirnames, filenames in os.walk(tdir, followlinks=True):
                if not filenames:
                    continue
                rel = os.path.relpath(dirpath, tdir)
                s_score = _size_score(rel)
                c_score = _cat_score(rel)
                for fn in filenames:
                    stem, ext = os.path.splitext(fn)
                    ext_l = ext.lower()
                    if ext_l not in EXTS:
                        continue
                    key = stem if stem in wanted else wanted_lower.get(stem.lower())
                    if key is None:
                        continue
                    score = (theme_prio, c_score, s_score, _ext_score(ext_l))
                    prev = found.get(key)
                    if prev is None or score > prev[0]:
                        found[key] = (score, os.path.join(dirpath, fn))

    # Pixmaps fallback for anything still unresolved
    if len(found) < len(wanted):
        for pdir in PIXMAP_BASES:
            if not os.path.isdir(pdir):
                continue
            try:
                for fn in os.listdir(pdir):
                    stem, ext = os.path.splitext(fn)
                    ext_l = ext.lower()
                    if ext_l not in EXTS:
                        continue
                    key = stem if stem in wanted else wanted_lower.get(stem.lower())
                    if key is not None and key not in found:
                        full = os.path.join(pdir, fn)
                        if os.path.isfile(full):
                            found[key] = ((0, 0, 0, _ext_score(ext_l)), full)
            except OSError:
                continue

    return {k: v[1] for k, v in found.items()}


def main() -> int:
    theme = sys.argv[1].strip() if len(sys.argv) > 1 else ""
    names = []
    for line in sys.stdin:
        s = line.strip()
        if s == "__END__":
            break
        if s:
            names.append(s)
    if not names:
        return 0

    direct: dict[str, str] = {}
    to_lookup: set[str] = set()
    for n in names:
        if n.startswith("file://") or n.startswith("image://"):
            direct[n] = n
        elif os.path.isabs(n) and os.path.isfile(n):
            direct[n] = n
        else:
            to_lookup.add(n)

    resolved = build_index(theme, to_lookup)
    for n in names:
        p = direct.get(n) or resolved.get(n, "")
        print(f"{n}\t{p}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
