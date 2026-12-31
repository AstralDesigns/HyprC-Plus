pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// ═══════════════════════════════════════════════════════════════════════════
//  ClipboardState.qml — cliphist-backed clipboard history for the launcher.
//
//  "cliphist list" lines are "INDEX\tCONTENT" (max 80 rows). Binary image
//  entries are lazily decoded into tmpfs thumbnails so cards render real
//  previews without blocking the UI or bloating RAM. Full text entries can
//  be decoded on demand for the expanded lightbox preview.
// ═══════════════════════════════════════════════════════════════════════════

QtObject {
    id: root

    // entries: [{ index, raw, text, isImage, imgExt, imgSize, imgDims, thumbPath }]
    property var entries: []
    property bool loading: false
    property bool failed: false
    property int thumbEpoch: 0

    readonly property int maxEntries: 80
    readonly property string _thumbDir: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/hyprcandy-clip-thumbs"

    // Map of cliphist index -> decoded tmpfs path once ready.
    property var _thumbs: ({})
    property var _thumbQueue: []
    property bool _thumbBusy: false

    // Full text decode state for the lightbox preview (cached per cliphist index
    // so immediate re-previews never drop back to the truncated card snippet).
    property string decodedText: ""
    property bool decodingText: false
    property int decodedIndex: -1
    property var _decodedCache: ({})

    function thumbFor(idx) {
        return root._thumbs[idx] || ""
    }

    function refresh() {
        loading = true
        failed = false
        if (!_listProc.running) _listProc.running = true
    }

    function clear() {
        entries = []
        _thumbs = ({})
        _thumbQueue = []
        decodedText = ""
        decodedIndex = -1
        _decodedCache = ({})
        thumbEpoch++
        _wipeProc.running = false
        _wipeProc.running = true
    }

    function restore(rawLine) {
        _decodeProc._line = rawLine
        _decodeProc.running = false
        _decodeProc.running = true
    }

    function requestThumb(entry) {
        if (!entry || !entry.isImage) return
        const idx = entry.index
        if (root._thumbs[idx]) return
        for (let i = 0; i < root._thumbQueue.length; i++) {
            if (root._thumbQueue[i].index === idx) return
        }
        root._thumbQueue.push(entry)
        root._pumpThumbQueue()
    }

    function _pumpThumbQueue() {
        if (_thumbBusy || _thumbQueue.length === 0) return
        const next = _thumbQueue.shift()
        _thumbBusy = true
        const ext = (next.imgExt || "png").toLowerCase()
        const outPath = _thumbDir + "/clip-" + next.index + "." + ext
        _thumbProc._idx = next.index
        _thumbProc._out = outPath
        _thumbProc._line = next.raw
        _thumbProc.running = false
        _thumbProc.running = true
    }

    function decodeFullText(entry) {
        if (!entry) return
        const idx = entry.index
        decodedIndex = idx
        if (_decodedCache[idx] !== undefined && _decodedCache[idx].length > 0) {
            decodedText = _decodedCache[idx]
            decodingText = false
            return
        }
        decodedText = ""
        decodingText = true
        _textDecodeProc._idx = idx
        _textDecodeProc._line = entry.raw
        if (_textDecodeProc.running) _textDecodeProc.running = false
        Qt.callLater(function() { _textDecodeProc.running = true })
    }

    function _parse(text) {
        const out = []
        const lines = text.split("\n")
        const imgRe = /^\[\[\s*binary data\s+(.+?)\s+(png|jpe?g|webp|gif|bmp)\s+(\d+x\d+)\s*\]\]$/i
        for (const line of lines) {
            if (!line) continue
            const tab = line.indexOf("\t")
            if (tab === -1) continue
            const idx = parseInt(line.substring(0, tab), 10)
            const content = line.substring(tab + 1)
            const m = content.match(imgRe)
            if (m) {
                out.push({
                    "index":   idx,
                    "raw":     line,
                    "text":    content,
                    "isImage": true,
                    "imgSize": m[1].trim(),
                    "imgExt":  m[2].toLowerCase(),
                    "imgDims": m[3].trim(),
                })
            } else {
                out.push({
                    "index":   idx,
                    "raw":     line,
                    "text":    content.length > 260
                        ? content.substring(0, 260) + "…"
                        : content,
                    "isImage": false,
                    "imgSize": "",
                    "imgExt":  "",
                    "imgDims": "",
                })
            }
            if (out.length >= maxEntries) break
        }
        entries = out
        loading = false
    }

    property Process _listProc: Process {
        command: ["cliphist", "list"]
        stdout: StdioCollector {
            onStreamFinished: {
                root._parse(this.text)
                if (this.text.trim().length === 0 && root.entries.length === 0)
                    root.failed = false
            }
        }
        onExited: function(exitCode) {
            if (exitCode !== 0) { root.failed = true; root.loading = false }
        }
    }

    property Process _wipeProc: Process {
        command: ["bash", "-c", "cliphist wipe; rm -rf \"$0\"", root._thumbDir]
    }

    property Process _decodeProc: Process {
        property string _line: ""
        command: ["sh", "-c",
            "printf %s \"$0\" | cliphist decode | wl-copy",
            _decodeProc._line]
    }

    property Process _thumbProc: Process {
        property int _idx: -1
        property string _out: ""
        property string _line: ""
        command: ["sh", "-c",
            "mkdir -p \"$0\" && [ -s \"$1\" ] || printf %s \"$2\" | cliphist decode > \"$1\"",
            root._thumbDir, _thumbProc._out, _thumbProc._line]
        onExited: function(code) {
            if (code === 0 && _thumbProc._idx >= 0) {
                const map = Object.assign({}, root._thumbs)
                map[_thumbProc._idx] = _thumbProc._out
                root._thumbs = map
                root.thumbEpoch++
            }
            root._thumbBusy = false
            root._pumpThumbQueue()
        }
    }

    property Process _textDecodeProc: Process {
        property int _idx: -1
        property string _line: ""
        command: ["sh", "-c",
            "printf %s \"$0\" | cliphist decode",
            _textDecodeProc._line]
        stdout: StdioCollector {
            onStreamFinished: {
                const txt = this.text
                if (_textDecodeProc._idx >= 0 && txt.length > 0) {
                    const cache = Object.assign({}, root._decodedCache)
                    cache[_textDecodeProc._idx] = txt
                    root._decodedCache = cache
                }
                if (root.decodedIndex === _textDecodeProc._idx)
                    root.decodedText = txt
                root.decodingText = false
            }
        }
        onExited: function() {
            root.decodingText = false
        }
    }
}
