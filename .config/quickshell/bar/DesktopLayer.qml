import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

// ══════════════════════════════════════════════════════════════════════════
//  DesktopLayer — pinned app icons on the Background Wayland layer.
//
//  Layer:      Background  (below Bottom)
//  Namespace:  quickshell:desktop
//  Exclusive:  Ignore  (never steals space from tiling)
//  Background: transparent
//
//  Add to hyprland.conf:
//    layerrule = blur,              quickshell:desktop
//    layerrule = ignorealpha 0.01,  quickshell:desktop
// ══════════════════════════════════════════════════════════════════════════

Item {
    id: desktopScope

    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: win
            required property var modelData
            screen: modelData

            color:         "transparent"
            visible:       Config.desktopVisible

            WlrLayershell.namespace: "quickshell:desktop"
            WlrLayershell.layer:     WlrLayer.Background

            anchors { top: true; bottom: true; left: true; right: true }

            // ── dGPU detection via switcheroo-control ──────────────────────
            property var  _gpuList:  []
            property bool _gpuReady: false

            Process {
                id: _gpuProc
                property string _buf: ""
                running: true
                command: ["bash", "-c",
                    "python3 -c \"\n" +
                    "import sys, json\n" +
                    "try:\n" +
                    "    import gi; gi.require_version('GLib','2.0'); from gi.repository import GLib, Gio\n" +
                    "    r = Gio.DBus.get_sync(Gio.BusType.SYSTEM,None).call_sync(" +
                    "'net.hadess.SwitcherooControl','/net/hadess/SwitcherooControl'," +
                    "'org.freedesktop.DBus.Properties','Get'," +
                    "GLib.Variant('(ss)',['net.hadess.SwitcherooControl','GPUs'])," +
                    "None,Gio.DBusCallFlags.NONE,-1,None)\n" +
                    "    gpus=[]\n" +
                    "    for g in r.unpack()[0]:\n" +
                    "        if g.get('Default',True): continue\n" +
                    "        ev=g.get('Environment',[]); env={}\n" +
                    "        for i in range(0,len(ev)-1,2): env[ev[i]]=ev[i+1]\n" +
                    "        gpus.append({'name':g.get('Name','dGPU'),'env':env})\n" +
                    "    print(json.dumps(gpus))\n" +
                    "except: print('[]')\n" +
                    "\" 2>/dev/null || echo '[]'"
                ]
                stdout: SplitParser {
                    splitMarker: "\n"
                    onRead: function(line) { _gpuProc._buf += line }
                }
                onExited: {
                    try { win._gpuList = JSON.parse(_gpuProc._buf) } catch (_) { win._gpuList = [] }
                    win._gpuReady = true
                }
            }

            // ── Mounted-disk drives (listed before pinned apps) ───────────
            // Enumerates real mount points directly under /mnt (findmnt only
            // lists actual mounts, so empty placeholder dirs are skipped) and
            // renders a harddisk glyph for each; clicking opens the file manager
            // at that mount. /proc + mount tables are pseudo-fs so inotify can't
            // watch them — a light poll keeps USB drives fresh without a reload.
            property var _disks: []        // [{ name, path }]

            function _applyDiskList(text) {
                const out = []
                const lines = text.split("\n")
                for (let i = 0; i < lines.length; i++) {
                    const p = lines[i].trim()
                    if (!p) continue
                    const base = p.split("/").filter(function (s) { return s !== "" }).pop()
                    out.push({ name: base || p, path: p })
                }
                win._disks = out
            }

            Process {
                id: diskScanProc
                running: false
                property string _buf: ""
                command: ["bash", "-c",
                    "findmnt -rno TARGET | grep -E '^/mnt/[^/]+$' | sort -u"]
                stdout: SplitParser {
                    splitMarker: "\n"
                    onRead: function(line) { diskScanProc._buf += line + "\n" }
                }
                onRunningChanged: if (running) _buf = ""
                onExited: win._applyDiskList(_buf)
            }

            Timer {
                id: diskScanTimer
                interval: 10000
                repeat: true
                running: Config.desktopVisible
                triggeredOnStart: true
                onTriggered: {
                    diskScanProc.running = false
                    diskScanProc.running = true
                }
            }

            // ── Drag state ────────────────────────────────────────────────
            // Track by class string rather than index so the opacity binding
            // stays correct across the brief period between _isDragging being
            // cleared and the Repeater rebuilding its delegates.
            property string _dragCls:      ""   // class of item being dragged
            property int    _dropAfterIdx: -1   // insert position (-1 = prepend)
            property bool   _isDragging:   false

            // ── Right-click context menu state ────────────────────────────
            property int    _menuAppIdx: -1
            property real   _menuX:       0
            property real   _menuY:       0
            property bool   _menuVisible: false

            // ── Workspace-dispatch state ──────────────────────────────────
            property string _wsPendingExec: ""
            property int    _wsPendingWs:    0

            // Step 1 — focus the target workspace immediately on button press
            Process {
                id: _wsDispatchProc
                running: false
            }

            // Step 2 — launch with workspace rule 50 ms later, matching the
            // GJS dock's GLib.timeout_add(50) pattern for Nautilus/Electron
            Timer {
                id: _wsLaunchTimer
                interval: 50
                repeat:   false
                onTriggered: {
                    if (win._wsPendingExec === "") return
                    _wsExecProc.command = [
                        "hyprctl", "dispatch",
                        "hl.dsp.exec_cmd('" + win._wsPendingExec +
                        "', { workspace = " + win._wsPendingWs + " })"
                    ]
                    _wsExecProc.running = false
                    _wsExecProc.running = true
                    win._wsPendingExec = ""
                    win._wsPendingWs   = 0
                }
            }

            Process {
                id: _wsExecProc
                running: false
            }

            function _showMenu(idx, mx, my) {
                _menuAppIdx = idx
                const mw = contextMenu.width
                const mh = contextMenu.implicitHeight
                _menuX = Math.min(mx, win.width  - mw - 8)
                _menuY = Math.min(my, win.height - mh - 8)
                _menuVisible = true
            }

            function _hideMenu() {
                _menuVisible = false
                _menuAppIdx  = -1
            }

            // ── Full-surface dismiss ───────────────────────────────────────
            MouseArea {
                anchors.fill: parent
                z: -1
                onClicked: win._hideMenu()
            }

            // ── Icon grid ─────────────────────────────────────────────────
            //  flow: TopToBottom with a height constraint makes the grid fill
            //  one column top-to-bottom, then wrap into a second column, etc.
            //  This way icons never go off the bottom of the screen.
            Flow {
                id: iconGrid
                readonly property bool _isShell: Config.barMode === "shell"
                anchors {
                    top:    parent.top
                    left:   parent.left
                    bottom: parent.bottom
                    topMargin:    _isShell ? (Config.shellArmThickness + 15) : (Config.barPosition === "top" ? (Config.barHeight + Config.outerMarginTop - 26) : 6)
                    bottomMargin: _isShell ? (Config.shellArmThickness + 6) : (Config.barPosition === "bottom" ? (Config.barHeight + Config.outerMarginBottom + 6) : 6)
                    leftMargin:   _isShell ? (Config.shellArmThickness + 6) : (Config.barPosition === "left" ? (Config.barHeight + 6) : 6)
                    rightMargin:  _isShell ? (Config.shellArmThickness + 6) : (Config.barPosition === "right" ? (Config.barHeight + 6) : 6)
                }
                // No explicit width — let it grow rightward as columns fill.
                // TopToBottom flow: items fill column top→bottom, wrap right.
                flow:    Flow.TopToBottom
                spacing: 4

                // ── Mounted-disk drives (rendered before the pinned apps) ──
                Repeater {
                    model: win._disks
                    delegate: Item {
                        id: diskItem
                        required property var modelData
                        readonly property string _name: modelData.name
                        readonly property string _path: modelData.path

                        width:  Config.desktopIconSize + 25
                        height: Config.desktopIconSize + Config.desktopLabelSize + 16

                        Rectangle {
                            anchors.centerIn: diskIcon
                            width:  diskIcon.width * 0.6
                            height: diskIcon.height * 0.85
                            radius: 10
                            color:  Theme.cSurface; opacity: 0.65
                        }

                        // nf-md-harddisk glyph (PUA — keep the \u{} escape)
                        Text {
                            id: diskIcon
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.top: parent.top
                            width:  Config.desktopIconSize
                            height: Config.desktopIconSize
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment:   Text.AlignVCenter
                            text:    "\u{F02CA}"
                            font.family: Config.fontFamily
                            font.pixelSize: Config.desktopIconSize * 0.9
                            color:   Theme.cWc13
                        }

                        Rectangle {
                            id: diskLabelBg
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.top: diskIcon.bottom
                            anchors.topMargin: 4
                            width:  Math.min(diskLabel.implicitWidth + 10, parent.width)
                            height: diskLabel.implicitHeight + 6
                            radius: Config.desktopLabelRadius
                            color:  Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                            Theme.cInversePrimary.b, 0.50)
                            border.width: 1
                            border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                                                  Config.barBorderColor.b, Config.barBorderAlpha)
                            Text {
                                id: diskLabel
                                anchors.centerIn: parent
                                width:            parent.width - 10
                                text:             diskItem._name
                                font.pixelSize:   Config.desktopLabelSize
                                font.weight:      Font.Bold
                                color:            Theme.cOnSurf
                                elide:            Text.ElideRight
                                maximumLineCount: 1
                                horizontalAlignment: Text.AlignHCenter
                            }
                        }

                        scale: diskMouse.containsMouse ? 1.07 : 1.0
                        Behavior on scale { NumberAnimation { duration: 100 } }

                        MouseArea {
                            id: diskMouse
                            anchors.fill:    parent
                            hoverEnabled:    true
                            cursorShape:     Qt.PointingHandCursor
                            onClicked:       win._openPath(diskItem._path)
                        }
                    }
                }

                Repeater {
                    id: iconRepeater
                    model: DesktopPinnedState.apps

                    delegate: Item {
                        id: iconItem
                        required property var modelData
                        required property int index

                        readonly property string _cls:       modelData["class"]     ?? ""
                        readonly property string _name:      modelData["name"]      ?? _cls
                        readonly property string _exec:      modelData["exec"]      ?? _cls
                        readonly property string _icon:      modelData["icon"]      ?? _cls.toLowerCase()
                        readonly property string _desktopId: modelData["desktopId"] ?? ""

                        // Fixed cell size — both dimensions explicit so Flow
                        // can pack them correctly in TopToBottom mode.
                        width:  Config.desktopIconSize + 25
                        height: Config.desktopIconSize + Config.desktopLabelSize + 16

                        // Resolved icon path — set by iconResolver below.
                        // Starts as "" so the fallback glyph shows while resolving.
                        property string _resolvedIcon: ""

                        // ── Per-icon resolver ──────────────────────────────
                        // Mirrors the SystemTray.qml pattern: one Process per
                        // delegate, argv[1] mode (no stdin), runs once per icon.
                        // DesktopLayer is a visual component so all Quickshell.Io
                        // types (including StdinWriter) are available here, unlike
                        // in the pragma Singleton DesktopPinnedState.qml context.
                        Process {
                            id: iconResolver
                            property string _buf: ""
                            command: ["python3", Config.barDir + "/tray-icon-resolve.py",
                                      iconItem._icon]
                            running: iconItem._icon !== ""
                            stdout: SplitParser {
                                splitMarker: "\n"
                                onRead: function(line) { iconResolver._buf += line }
                            }
                            onExited: {
                                const p = _buf.trim()
                                if (p) iconItem._resolvedIcon = p
                            }
                        }

                        // Re-resolve when the icon name changes (e.g. model refresh).
                        onModelDataChanged: {
                            _resolvedIcon = ""
                            iconResolver._buf = ""
                            iconResolver.running = false
                            iconResolver.running = iconItem._icon !== ""
                        }

                        readonly property string _iconSrc: {
                            // Subscribe to live icon-theme changes so icons swap
                            // in place without destroying DesktopLayer.
                            const _ep = IconThemeState.epoch
                            const _rev = IconThemeState.revision
                            if (_ep > 0) {
                                const themed = IconThemeState.iconPath(_icon)
                                if (themed) return themed
                                // If the resolver gave us a theme name (not an
                                // absolute file path), resolve it under the new
                                // theme too.
                                if (_resolvedIcon && !_resolvedIcon.startsWith("/") &&
                                    !_resolvedIcon.startsWith("file://") &&
                                    !_resolvedIcon.startsWith("image://")) {
                                    const rThemed = IconThemeState.iconPath(_resolvedIcon)
                                    if (rThemed) return rThemed
                                }
                            }
                            const r = _resolvedIcon
                            if (r !== "") {
                                if (r.startsWith("file://") || r.startsWith("image://"))
                                    return r
                                if (r.startsWith("/"))
                                    return "file://" + r
                                // Resolver returned a theme name — let Qt resolve it
                                return Quickshell.iconPath(r, "application-x-executable")
                            }
                            // Still resolving — use theme name directly as best-effort
                            if (_icon.startsWith("file://") || _icon.startsWith("image://"))
                                return _icon
                            if (_icon.startsWith("/"))
                                return "file://" + _icon
                            return Quickshell.iconPath(_icon, "application-x-executable")
                        }

                        // Fade the item being dragged. Compare by class string,
                        // not index — index can be stale for one frame after the
                        // model changes and gives the wrong item a ghost shadow.
                        opacity: (win._isDragging && win._dragCls === _cls) ? 0.35 : 1.0
                        Behavior on opacity { NumberAnimation { duration: 80 } }

                        // Drop-indicator: thin bar above this item when the drag
                        // cursor is positioned to insert before it.
                        Rectangle {
                            anchors.top:              parent.top
                            anchors.horizontalCenter: parent.horizontalCenter
                            width:  parent.width - 8
                            height: 3
                            radius: 2
                            color:  Theme.cPrimary
                            visible: win._isDragging
                                     && win._dropAfterIdx === (index - 1)
                                     && win._dragCls !== _cls
                                     && (index === 0
                                         || win._dragCls !== (DesktopPinnedState.apps[index - 1]?.["class"] ?? ""))
                        }

                        // ── Icon image ────────────────────────────────────
                        Image {
                            id: appIcon
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.top: parent.top
                            width:    Config.desktopIconSize
                            height:   Config.desktopIconSize
                            source:   iconItem._iconSrc
                            sourceSize: Qt.size(Config.desktopIconSize, Config.desktopIconSize)
                            smooth:   true
                            mipmap:   true
                            fillMode: Image.PreserveAspectFit

                            Text {
                                anchors.centerIn: parent
                                visible: appIcon.status !== Image.Ready
                                text:    ""
                                font.pixelSize: Config.desktopIconSize * 0.6
                                color:   Theme.cScrim
                            }
                        }

                        // ── Label ─────────────────────────────────────────
                        Rectangle {
                            id: labelBg
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.top: appIcon.bottom
                            anchors.topMargin: 4
                            width:  Math.min(nameLabel.implicitWidth + 10, parent.width)
                            height: nameLabel.implicitHeight + 6
                            radius: Config.desktopLabelRadius
                            color:  Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,Theme.cInversePrimary.b, 0.50) // Theme.cPanelBg 
                            border.width: 1
       			    border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                      			  Config.barBorderColor.b, Config.barBorderAlpha)

                            Text {
                                id: nameLabel
                                anchors.centerIn: parent
                                width:            parent.width - 10
                                text:             iconItem._name
                                font.pixelSize:   Config.desktopLabelSize
                                font.weight: 	  Font.Bold
                                color:            Theme.cOnSurf
                                elide:            Text.ElideRight
                                maximumLineCount: 1
                                horizontalAlignment: Text.AlignHCenter
                            }
                        }

                        // ── Hover scale (suppressed while dragging) ───────
                        scale: (!win._isDragging && iconMouse.containsMouse) ? 1.07 : 1.0
                        Behavior on scale { NumberAnimation { duration: 100 } }

                        // ── Input ─────────────────────────────────────────
                        MouseArea {
                            id: iconMouse
                            anchors.fill:    parent
                            hoverEnabled:    true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                            cursorShape:     win._isDragging
                                             ? Qt.ClosedHandCursor
                                             : Qt.PointingHandCursor

                            // Single-click: right = context menu, left = launch.
                            // Guard: ignore release if we just finished a drag.
                            onClicked: function(mouse) {
                                if (win._isDragging) return
                                if (mouse.button === Qt.RightButton) {
                                    const pt = iconItem.mapToItem(win.contentItem, mouse.x, mouse.y)
                                    win._showMenu(iconItem.index, pt.x, pt.y)
                                } else {
                                    _launchEntry(iconItem._desktopId, iconItem._exec, iconItem._cls)
                                    win._hideMenu()
                                }
                            }

                            // ── Drag: 200 ms hold disambiguates from click ──
                            onPressed: function(mouse) { dragStartTimer.start() }

                            onReleased: function(mouse) {
                                dragStartTimer.stop()
                                if (win._isDragging && win._dragCls === iconItem._cls) {
                                    // Commit reorder only if drop position changed
                                    const di    = win._dropAfterIdx
                                    const myIdx = iconItem.index
                                    const moved = (di !== myIdx) && (di !== myIdx - 1)
                                    // Always clear drag state first — prevents the
                                    // ghost from lingering while reorderApp runs
                                    win._isDragging   = false
                                    win._dragCls      = ""
                                    win._dropAfterIdx = -1
                                    if (moved) {
                                        const apps     = DesktopPinnedState.apps
                                        const afterCls = (di < 0) ? ""
                                                       : (apps[di]?.["class"] ?? "")
                                        DesktopPinnedState.reorderApp(iconItem._cls, afterCls)
                                    }
                                }
                            }

                            onPositionChanged: function(mouse) {
                                if (!win._isDragging || win._dragCls !== iconItem._cls) return

                                // Map pointer into iconGrid space.
                                // In TopToBottom flow the items are arranged in columns,
                                // so we need to find the closest item by 2D distance
                                // rather than just Y position.
                                const gpt = iconItem.mapToItem(iconGrid, mouse.x, mouse.y)

                                const cellW = Config.desktopIconSize + 16
                                const cellH = Config.desktopIconSize + Config.desktopLabelSize + 22 + 16
                                const total  = DesktopPinnedState.apps.length
                                const dCount = win._disks.length      // prepended disk cells
                                const full   = total + dCount

                                // How many items fit in one column?
                                const colCap = Math.max(1, Math.floor(
                                    (win.height - 36) / cellH  // 36 = 18*2 margins
                                ))

                                // Which column and row is the pointer in?
                                const col = Math.max(0, Math.floor(gpt.x / cellW))
                                const row = Math.max(0, Math.floor(gpt.y / cellH))
                                // Slot in the FULL grid (disks occupy the first dCount
                                // cells), shifted into apps-space so reorder indices
                                // are unaffected by the prepended disk entries.
                                const fullIdx = Math.min(col * colCap + row, full - 1)

                                // Is pointer in the top half or bottom half of that cell?
                                const cellLocalY = gpt.y - row * cellH
                                const dropAfterFull = (cellLocalY >= cellH / 2) ? fullIdx : fullIdx - 1
                                const dropAfter = dropAfterFull - dCount

                                win._dropAfterIdx = Math.max(-1, Math.min(dropAfter, total - 1))
                            }

                            onCanceled: {
                                dragStartTimer.stop()
                                if (win._isDragging && win._dragCls === iconItem._cls) {
                                    win._isDragging   = false
                                    win._dragCls      = ""
                                    win._dropAfterIdx = -1
                                }
                            }

                            Timer {
                                id: dragStartTimer
                                interval: 200
                                repeat:   false
                                onTriggered: {
                                    if (iconMouse.pressed) {
                                        win._isDragging   = true
                                        win._dragCls      = iconItem._cls
                                        win._dropAfterIdx = iconItem.index
                                        win._hideMenu()
                                    }
                                }
                            }
                        }
                    }
                }

                // Drop-indicator at the very end (insert after last item).
                Item {
                    width:  Config.desktopIconSize + 16
                    height: 8
                    Rectangle {
                        anchors.top:              parent.top
                        anchors.horizontalCenter: parent.horizontalCenter
                        width:  parent.width - 8
                        height: 3
                        radius: 2
                        color:  Theme.cPrimary
                        visible: win._isDragging
                                 && win._dropAfterIdx === DesktopPinnedState.apps.length - 1
                                 && win._dragCls !== (DesktopPinnedState.apps[DesktopPinnedState.apps.length - 1]?.["class"] ?? "_")
                    }
                }
            }

            // ── Inline context menu ────────────────────────────────────────
            Rectangle {
                id: contextMenu
                x: win._menuX
                y: win._menuY
                visible:        win._menuVisible && win._menuAppIdx >= 0
                z:              100
                color:          Theme.cOnSecondary
                radius:         8
                width:          180
                implicitHeight: menuCol.implicitHeight + 16
                border.width:   0
                layer.enabled:  true

                readonly property var _app: (win._menuAppIdx >= 0 && win._menuAppIdx < DesktopPinnedState.apps.length)
                                            ? DesktopPinnedState.apps[win._menuAppIdx]
                                            : null

                MouseArea { anchors.fill: parent; onClicked: {} }

                Column {
                    id: menuCol
                    anchors { top: parent.top; left: parent.left; right: parent.right; margins: 8 }
                    spacing: 2

                    // Header row — click anywhere on it to dismiss.
                    // This is the primary dismiss path: clicks outside the
                    // mask fall through to widgets, so there is no background
                    // MouseArea that can catch an "outside" click.
                    Item {
                        width:  parent.width
                        height: _headerText.implicitHeight + 12

                        Text {
                            id: _headerText
                            anchors.centerIn: parent
                            width:          parent.width - 20
                            text:           contextMenu._app ? (contextMenu._app["name"] ?? "") : ""
                            font.pixelSize: Config.desktopLabelSize + 1
                            font.bold:      true
                            color:          Theme.cPrimary
                            elide:          Text.ElideRight
                            horizontalAlignment: Text.AlignHCenter
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape:  Qt.PointingHandCursor
                            onClicked:    win._hideMenu()
                        }
                    }

                    Rectangle { width: parent.width; height: 1; color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2) }

                    DeskMenuBtn {
                        label: "Launch"
                        onTriggered: {
                            if (contextMenu._app)
                                _launchEntry(contextMenu._app["desktopId"] ?? "",
                                             contextMenu._app["exec"]      ?? "",
                                             contextMenu._app["class"]     ?? "")
                            win._hideMenu()
                        }
                    }

                    // dGPU launch section — only on hybrid-graphics systems
                    Loader {
                        active: win._gpuReady && win._gpuList.length > 0
                        width:  parent.width
                        sourceComponent: Column {
                            spacing: 2
                            Rectangle {
                                width: parent.width; height: 1
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                            }
                            Text {
                                width: parent.width
                                text: "Launch with dGPU"
                                font.pixelSize: Config.desktopLabelSize - 1
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                horizontalAlignment: Text.AlignHCenter
                                topPadding: 2; bottomPadding: 2
                            }
                            Repeater {
                                model: win._gpuList
                                delegate: DeskMenuBtn {
                                    required property var modelData
                                    label: _abbrevGpu(modelData.name ?? "dGPU")
                                    onTriggered: {
                                        if (contextMenu._app)
                                            _launchOnGpu(contextMenu._app["exec"] || contextMenu._app["class"],
                                                         modelData.env ?? {})
                                        win._hideMenu()
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        width: parent.width; height: 1
                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                    }

                    DeskMenuBtn {
                        label: "Unpin from desktop"
                        onTriggered: {
                            if (contextMenu._app) {
                                const cls = contextMenu._app["class"]
                                win._hideMenu()
                                DesktopPinnedState.removeApp(cls)
                            }
                        }
                    }

                    // ── Open on Workspace 1-10 ─────────────────────────────
                    // Mirrors the GJS dock _attachWsSubPopover pattern:
                    //   1. hl.dsp.focus({ workspace = N }) immediately
                    //   2. hl.dsp.exec_cmd('...', { workspace = N }) after 50 ms
                    //      — the delay avoids Nautilus/Electron race conditions.
                    Rectangle {
                        width: parent.width; height: 1
                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                    }

                    Text {
                        width:              parent.width
                        text:               "Open on Workspace"
                        font.pixelSize:     Config.desktopLabelSize - 1
                        color:              Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                    Theme.cPrimary.b, 0.6)
                        horizontalAlignment: Text.AlignHCenter
                        topPadding:    2
                        bottomPadding: 2
                    }

                    Rectangle {
                        width: parent.width; height: 1
                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                    }

                    Grid {
                        width:         parent.width
                        columns:       2
                        columnSpacing: 4
                        rowSpacing:    2

                        Repeater {
                            model: 10
                            delegate: DeskMenuBtn {
                                required property int index
                                readonly property int _wsNum: index + 1
                                label: "→ WS " + _wsNum
                                width: (parent.width - 4) / 2

                                onTriggered: {
                                    if (!contextMenu._app) return
                                    const exec = (contextMenu._app["exec"] || contextMenu._app["class"] || "")
                                                 .replace(/%[UuFfIiDdNnVvKk]/g, "").trim()
                                    const ws   = _wsNum   // capture before hideMenu nulls the app
                                    // Terminal=true probe also needs the record
                                    // (entry lookup), so decide before hiding.
                                    const tui  = TuiLaunch.entryNeedsTerminal(
                                                 contextMenu._app["desktopId"] ?? "",
                                                 contextMenu._app["class"] ?? "")
                                    win._hideMenu()
                                    if (exec === "") return

                                    // Step 1: switch workspace focus
                                    _wsDispatchProc.command = [
                                        "hyprctl", "dispatch",
                                        "hl.dsp.focus({ workspace = " + ws + " })"
                                    ]
                                    _wsDispatchProc.running = false
                                    _wsDispatchProc.running = true

                                    // Step 2: launch with workspace rule after 50 ms
                                    // (TUIs get the tty wrapper -- the exec_cmd
                                    // dispatcher would run them bare, no tty)
                                    win._wsPendingExec = tui ? TuiLaunch.wsCommand(exec) : exec
                                    win._wsPendingWs   = ws
                                    _wsLaunchTimer.restart()
                                }
                            }
                        }
                    }
                }
            }

            // ── Reusable menu button ───────────────────────────────────────
            component DeskMenuBtn: Rectangle {
                id: _btn
                property string label: ""
                signal triggered()
                width:  parent?.width ?? 164
                height: _btnLabel.implicitHeight + 10
                radius: 6
                color:  _btnMa.containsMouse
                        ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                        : "transparent"
                Behavior on color { ColorAnimation { duration: 80 } }
                Text {
                    id: _btnLabel
                    anchors.centerIn: parent
                    text:           _btn.label
                    font.pixelSize: Config.desktopLabelSize
                    color:          Theme.cPrimary
                }
                MouseArea {
                    id: _btnMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape:  Qt.PointingHandCursor
                    onClicked:    _btn.triggered()
                }
            }

            // ── Launch helpers ─────────────────────────────────────────────
            // Prefer DesktopEntries.byId(desktopId).execute() — this handles
            // DBus activation, startup notification, env propagation, and
            // Wayland-specific startup protocols correctly for every app type
            // (Flatpak, native GTK, Qt, Electron, etc.).
            // Falls back to bash exec for entries whose desktopId is unknown.

            property string _pendingCmd: ""

            Timer {
                id: _launchTimer
                interval: 0
                repeat:   false
                onTriggered: {
                    if (win._pendingCmd !== "") {
                        _launchProc.command = ["bash", "-c", win._pendingCmd]
                        _launchProc.running = true
                        win._pendingCmd = ""
                    }
                }
            }

            // Primary launch path: use entry.execute() when we have a valid ID.
            // Terminal=true entries are routed through TuiLaunch (execute()
            // ignores runInTerminal; see TuiLaunch.qml).
            function _launchEntry(desktopId, exec, cls) {
                // Try DesktopEntries.byId with all the same variants that
                // _resolveApps() tried so we never miss an entry at launch time.
                if (desktopId && desktopId !== "") {
                    const entry = DesktopEntries.byId(desktopId)
                    if (entry) { TuiLaunch.launchEntry(entry, exec); return }
                }
                // byId miss — try common variants of the class name
                const variants = [cls, cls.toLowerCase(),
                                  cls.split('.').pop(),
                                  cls.split('.').pop().toLowerCase()]
                for (const v of variants) {
                    const e = DesktopEntries.byId(v)
                    if (e) { TuiLaunch.launchEntry(e); return }
                }
                // Exec-binary scan: match cls against the binary name in each
                // entry's Exec= field.  Handles wrapper-launcher desktops like
                // spotify (WM class) → spotify-launcher (Exec binary), where
                // byId("spotify") finds nothing but the binary prefix matches.
                const normCls = cls.split('.').pop().toLowerCase()
                const total   = DesktopEntries.applications.count
                for (let i = 0; i < total; i++) {
                    const e = DesktopEntries.applications.get(i)
                    if (!e || !e.execString) continue
                    const bin = e.execString.trim().split(/\s+/)[0].split('/').pop().toLowerCase()
                    if (bin === normCls
                            || bin.startsWith(normCls + "-")
                            || bin.endsWith("-" + normCls)) {
                        TuiLaunch.launchEntry(e); return
                    }
                }
                // Final fallback: strip field codes and run via bash
                _launchApp(exec || cls)
            }

            function _launchApp(exec) {
                if (!exec || exec === "") return
                const clean = exec.replace(/%[UuFfIiDdNnVvKk]/g, "").trim()
                _launchProc.running = false
                win._pendingCmd = clean + " &"
                _launchTimer.restart()
            }

            // Open a directory (a mounted disk) in a GUI file manager. We must NOT
            // use xdg-open/gio here — on this setup the inode/directory default is
            // a terminal (kitty-open.desktop), which is what xdg-open launched.
            // Resolve a real FM binary instead (nautilus first, then common others),
            // falling back to xdg-open only if none is installed. Path is passed as
            // a positional arg ($1) so no shell-quoting of the mount point is needed.
            function _openPath(path) {
                if (!path || path === "") return
                diskOpenProc._path = path
                diskOpenProc.running = false
                diskOpenProc.running = true
            }

            Process {
                id: diskOpenProc
                property string _path: ""
                running: false
                command: _path ? ["bash", "-c",
                    "fm=''; for c in nautilus nemo thunar dolphin pcmanfm caja; do " +
                    "command -v \"$c\" >/dev/null 2>&1 && fm=\"$c\" && break; done; " +
                    "[ -z \"$fm\" ] && fm=xdg-open; \"$fm\" \"$1\" >/dev/null 2>&1 &",
                    "--", _path] : ["bash", "-c", "true"]
            }

            function _launchOnGpu(exec, envObj) {
                if (!exec || exec === "") return
                const clean = exec.replace(/%[UuFfIiDdNnVvKk]/g, "").trim()
                let envStr = ""
                for (const [k, v] of Object.entries(envObj ?? {}))
                    envStr += k + "=" + v + " "
                _launchProc.running = false
                win._pendingCmd = envStr + clean + " &"
                _launchTimer.restart()
            }

            function _abbrevGpu(name) {
                return name
                    .replace(/^Advanced Micro Devices,?\s*Inc\.?\s*\[AMD\/ATI\]\s*/i, "")
                    .replace(/^NVIDIA\s+Corporation\s*/i, "")
                    .replace(/^Intel\s+Corporation\s*/i, "")
                    .slice(0, 32)
            }

            Process {
                id: _launchProc
                running: false
            }

            // One-shot timer: re-resolve icons after startup so any that
            // missed the icon theme index window get a second chance.
            Timer {
                interval: 500
                repeat:   false
                running:  true
                onTriggered: DesktopPinnedState.forceRefresh()
            }

            Process {
                id: _writeProc
                running: false
            }

            // NOTE: desktop-pinned persistence moved into DesktopPinnedState
            // itself (singleton-owned Process on saveRequested) so the qs dock
            // can pin to desktop even while this layer is unloaded.
        }
    }
}
