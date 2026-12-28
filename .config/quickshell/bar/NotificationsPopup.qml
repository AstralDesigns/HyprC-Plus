pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland

// ═══════════════════════════════════════════════════════════════════════════
//  NotificationsPopup — toast window + history panel
//  Reads Config directly. Uses NotificationsState singleton for all data/logic.
// ═══════════════════════════════════════════════════════════════════════════

Item {
    id: notifRoot
    visible: NotificationsState.historyVisible || toastWindow.visible

    // ═══════════════════════════════════════════════════════════════════
    //  TOAST WINDOW
    // ═══════════════════════════════════════════════════════════════════
    PanelWindow {
        id: toastWindow
        // Keep the window mapped briefly after the last toast leaves so its
        // remove transition can finish (same exit-delay pattern as history).
        property bool _hasToasts: NotificationsState.notifications.length > 0
        on_HasToastsChanged: if (!_hasToasts) _toastExitDelay.restart()
        Timer { id: _toastExitDelay; interval: 260; repeat: false }
        // Pre-remove list height, held through the exit slide so the surface
        // never collapses onto (and clips) the dying delegate.
        property real _holdH: 0
        Timer { id: _holdTimer; interval: 260; repeat: false
            onTriggered: toastWindow._holdH = 0
        }
        visible: !NotificationsState.historyVisible && (_hasToasts || _toastExitDelay.running)
        // ── Fixed-size surface (history-panel pattern) ─────────────────────
        // Resizing a mapped layer surface makes the compositor scale the
        // stale buffer into the new size for a frame — survivors visibly
        // squish/shimmer (animated OR instant). The history window avoids it
        // by keeping implicitHeight at screen height and animating only the
        // inner panel; we do the same: the surface NEVER resizes while
        // mapped, and an input mask keeps the transparent rest click-through.
        mask: Region { item: toastList }
        WlrLayershell.namespace: "quickshell:notifications:toasts"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: {
            for (let i = 0; i < NotificationsState.notifications.length; i++)
                if (NotificationsState.notifications[i].isPrompt &&
                    NotificationsState.notifications[i].promptType === "pair_pin")
                    return WlrKeyboardFocus.OnDemand
            return WlrKeyboardFocus.None
        }
        readonly property bool _barAtBottom: Config.barPosition === "bottom"
        readonly property real _barGap: Config.barMode === "fixed"
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
            : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginTop) : Config.outerMarginTop) + Config.barHeight + 6)
        readonly property real _barGapBot: Config.barMode === "fixed"
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
            : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginBottom) : Config.outerMarginBottom) + Config.barHeight + 6)
        anchors { top: !_barAtBottom; bottom: _barAtBottom; left: true }
        margins {
            top:    _barAtBottom ? 10 : _barGap
            bottom: _barAtBottom ? _barGapBot : 10
            left:   Config.barMode === "fixed" ? (Config.shellArmThickness + 6) : Config.barMode === "shell" ? (Config.shellArmThickness + 6) : 6
        }
        implicitWidth:  364
        implicitHeight: (screen ? screen.height : 1080)
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore

        // ── Stable-identity toast model ─────────────────────────────────
        // NotificationsState.notifications is a var array that gets wholesale
        // reassigned on every change; feeding it straight to a view would
        // rebuild every delegate (replayed fade-ins, progress bars resetting).
        // This ListModel mirrors it by id so delegates survive array swaps:
        // only genuinely new/removed toasts are inserted/removed.
        ListModel { id: toastModel }
        // Object references written on the last sync, in model order. Lets the
        // shim skip re-set()ting unchanged survivors (which re-renders the card
        // and reads as a flicker when a neighbour leaves).
        property var _lastSynced: []
        function _syncToastModel() {
            const arr = NotificationsState.notifications
            const preH = toastList.contentHeight
            let removed = false
            // Drop rows whose id vanished (backwards so indices stay valid).
            for (let i = toastModel.count - 1; i >= 0; i--) {
                const rid = toastModel.get(i).n.id
                let found = false
                for (let j = 0; j < arr.length; j++)
                    if (arr[j].id === rid) { found = true; break }
                if (!found) { removed = true; toastModel.remove(i) }
            }
            // Walk the array front-to-back: update survivors in place, move
            // out-of-order ones, insert newcomers at their array index.
            for (let j = 0; j < arr.length; j++) {
                if (j < toastModel.count && toastModel.get(j).n.id === arr[j].id) {
                    // set() (not setProperty): insert creates the role with
                    // ListModel's object typing, setProperty's variant-map
                    // typing mismatches it and warns on every update. Only
                    // rewrite when the state object actually changed (or is a
                    // live prompt); unchanged survivors keep their delegate.
                    if (toastWindow._lastSynced[j] !== arr[j] || arr[j].isPrompt)
                        toastModel.set(j, { n: arr[j] })
                    continue
                }
                let k = -1
                for (let m = j + 1; m < toastModel.count; m++)
                    if (toastModel.get(m).n.id === arr[j].id) { k = m; break }
                if (k >= 0) toastModel.move(k, j, 1)
                else toastModel.insert(j, { n: arr[j] })
            }
            // Hold the pre-remove height briefly so the window surface does not
            // collapse onto the dying delegate and clip its exit slide.
            if (removed) {
                toastWindow._holdH = Math.max(toastWindow._holdH, preH)
                _holdTimer.restart()
            }
            toastWindow._lastSynced = arr.slice()
        }
        Connections {
            target: NotificationsState
            function onNotificationsChanged() { toastWindow._syncToastModel() }
        }
        Component.onCompleted: _syncToastModel()

        ListView {
            id: toastList
            // Pin to the bar-side edge of the now screen-tall surface.
            anchors {
                top: toastWindow._barAtBottom ? undefined : parent.top
                bottom: toastWindow._barAtBottom ? parent.bottom : undefined
                left: parent.left
                right: parent.right
            }
            height: Math.max(contentHeight, toastWindow._holdH)
            spacing: 6
            interactive: false
            keyNavigationEnabled: false
            boundsBehavior: Flickable.StopAtBounds
            // Index 0 is newest: keep it nearest the bar in both positions.
            verticalLayoutDirection: toastWindow._barAtBottom ? ListView.BottomToTop : ListView.TopToBottom
            model: toastModel

            // Entry/exit motion animates the delegate's own _swipeX/_exitFade
            // so the opacity binding stays live and survivors are untouched.
            add: Transition {
                ParallelAnimation {
                    NumberAnimation { property: "_swipeX"; from: -40; to: 0; duration: 240; easing.type: Easing.OutCubic }
                    NumberAnimation { property: "_exitFade"; from: 0; to: 1; duration: 220; easing.type: Easing.OutCubic }
                }
            }
            remove: Transition {
                // Target x/opacity directly: animating the intermediate _swipeX
                // (which x is bound to) does not propagate during a remove
                // transition, leaving the toast fading in place. The dying
                // delegate no longer needs its swipe bindings, so overriding
                // x/opacity here is safe.
                ParallelAnimation {
                    NumberAnimation { property: "x"; to: -420; duration: 220; easing.type: Easing.OutCubic }
                    NumberAnimation { property: "opacity"; to: 0; duration: 220; easing.type: Easing.OutCubic }
                }
            }
            displaced: Transition {
                NumberAnimation { properties: "y"; duration: 200; easing.type: Easing.OutCubic }
            }
            move: Transition {
                NumberAnimation { properties: "y"; duration: 200; easing.type: Easing.OutCubic }
            }

            delegate: Item {
                    id: toastDelegate
                    required property var n
                    readonly property var notif: n
                    readonly property real progressTimestamp: notif.timestamp
                    property bool _hov: toastHover.hovered
                    property real _radius: 14
                    property real _swipeX: 0
                    property real _exitFade: 1
                    property bool _dismissing: false
                    property bool _swipeLock: false

                    HoverHandler { id: toastHover }
                    on_HovChanged: NotificationsState.setToastHovered(toastDelegate.notif.id, _hov)
                    Component.onDestruction: NotificationsState.setToastHovered(toastDelegate.notif.id, false)

                    height: cardInner.implicitHeight + 24 + (progTrackItem.visible ? 4 : 0)
                    width: ListView.view.width
                    x: _swipeX
                    opacity: _exitFade * (1.0 - Math.min(Math.abs(_swipeX) / 160, 0.55))
                    // The swipe Behavior only owns _swipeX during live gestures;
                    // view transitions drive it otherwise (guards below).
                    Behavior on _swipeX {
                        enabled: !_swipeLock && !ListView.delayRemove && !ListView.add && !ListView.displaced && !ListView.move
                        NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
                    }
                    Behavior on _exitFade { NumberAnimation { duration: 150 } }

                    function _commitDismiss() {
                        if (_dismissing) return
                        _dismissing = true
                        _exitFade = 0
                        _swipeX = (_swipeX >= 0 ? 1 : -1) * (width + 40)
                        swipeExitTimer.restart()
                    }
                    function _endSwipe() {
                        _swipeLock = false
                        if (_dismissing) return
                        if (Math.abs(_swipeX) >= width * 0.35) _commitDismiss()
                        else _swipeX = 0
                    }
                    Timer { id: toastSwipeIdle; interval:200; repeat:false; onTriggered: _endSwipe() }
                    Timer { id: swipeExitTimer; interval:240; repeat:false
                        onTriggered: NotificationsState.dismissNotification(notif.id) }

                    layer.enabled: !toastDelegate._sw
                    layer.effect: toastDelegate._sw ? null : toastRoundMaskEffect
                    readonly property bool _sw: GraphicsInfo.api === GraphicsInfo.Software
                    Component {
                        id: toastRoundMaskEffect
                        MultiEffect {
                            maskEnabled:true; maskSource:toastRoundMask
                            maskThresholdMin:0.5; maskSpreadAtMin:1.0
                        }
                    }
                    Rectangle {
                        id: toastRoundMask; anchors.fill:parent; radius:parent._radius
                        color:"white"; opacity:0; layer.enabled:!toastDelegate._sw
                    }

                    // Blurred backdrop (GPU-only — static translucent card rect shows underneath on software)
                    Item {
                        anchors.fill:parent; visible:!toastDelegate._sw; layer.enabled:!toastDelegate._sw
                        layer.effect: toastDelegate._sw ? null : toastBlurEffect
                        Component {
                            id: toastBlurEffect
                            MultiEffect { blurEnabled:true; blur:0.0; blurMax:48 }
                        }
                        Rectangle {
                            x:-parent.x; y:-parent.y; width:toastWindow.width; height:toastWindow.height
                            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.10)
                        }
                    }

                    // Card surface — static backdrop frame (the ring showing in
                    // the margins around the inner panel). Hover deliberately
                    // does NOT touch this rect: the dim/highlight is applied only
                    // to the inner floating panel below, so the whole toast no
                    // longer darkens when the pointer enters it.
                    Rectangle {
                        anchors.fill:parent; radius:parent._radius
                        color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.80)
                        border.width:1
                        border.color: notif.urgency>=2 ? Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.6)
                            : notif.category==="bt" ? Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.5)
                            : Qt.rgba(Theme.cOutVar.r,Theme.cOutVar.g,Theme.cOutVar.b,0.38)
                    }

                    // Inner floating panel — OnSecondary 0.50 / 0.80 on hover.
                    // 8px clearance all around; left side measures from the
                    // urgency bar (6px wide) outward, radius fixed at 12.
                    Rectangle {
                        anchors {
                            left: parent.left; right: parent.right
                            top: parent.top;   bottom: parent.bottom
                            leftMargin: 10    // 6px urgency bar + 2px gap
                            rightMargin: 8
                            topMargin: 8
                            bottomMargin: 8
                        }
                        radius: 12
                        color: _hov ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.80)
                            : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.50)
                        Behavior on color { ColorAnimation { duration:100 } }
                    }

                    // Urgency accent bar
                    Rectangle { x:0;y:0;width:6; height:parent.height-parent._radius
                        color: notif.urgency>=2?Theme.cErr : notif.category==="bt"?Theme.cPrimaryContainer
                            : notif.category==="media.playing"?Qt.rgba(Theme.cPrimary.r, Theme.cPrimaryContainer.g, Theme.cPrimaryContainer.b,1)
                            : Qt.rgba(Theme.cInversePrimary.r, Theme.cPrimaryContainer.g, Theme.cPrimaryContainer.b,1) }
                    Rectangle { x:0;width:6;radius:3; y:parent.height-parent._radius*2; height:parent._radius*2
                        color: notif.urgency>=2?Theme.cErr : notif.category==="bt"?Theme.cPrimary
                            : notif.category==="media.playing"?Qt.rgba(Theme.cPrimary.r, Theme.cPrimaryContainer.g, Theme.cPrimaryContainer.b,1)
                            : Qt.rgba(Theme.cInversePrimary.r, Theme.cPrimaryContainer.g, Theme.cPrimaryContainer.b,1) }

                    // Progress bar — smooth continuous drain (matches lockscreen toasts)
                    Item {
                        id: progTrackItem
                        visible: !notif.isPrompt && notif.urgency < 2
                        // Inset by the card radius so the 3px bar always lands on the
                        // FLAT part of the bottom border. In GPU mode the delegate's
                        // rounded layer mask (toastRoundMaskEffect) clips the corners;
                        // that mask is disabled under software rendering, so without
                        // this inset the bar's ends poked straight past the rounded
                        // card border. Rounded ends keep it visually inside the frame.
                        anchors { bottom: parent.bottom; left: parent.left; right: parent.right
                                  leftMargin: toastDelegate._radius; rightMargin: toastDelegate._radius }
                        height: 3
                        z: 10
                        clip: true
                        property real _age: 0
                        function _syncAge() {
                            progTrackItem._age = Math.min(
                                1,
                                NotificationsState.toastElapsed(toastDelegate.notif) / NotificationsState.toastDurationMs
                            )
                        }
                        onVisibleChanged: if (visible) _syncAge()
                        Connections {
                            target: toastDelegate
                            function onProgressTimestampChanged() {
                                NotificationsState.resetToastPause(toastDelegate.notif.id)
                                if (toastDelegate._hov)
                                    NotificationsState.setToastHovered(toastDelegate.notif.id, true)
                                progTrackItem._age = 0
                            }
                            function on_HovChanged() {
                                Qt.callLater(progTrackItem._syncAge)
                            }
                        }
                        Timer {
                            interval: 100
                            repeat: true
                            running: progTrackItem.visible && !toastDelegate._hov
                            onTriggered: progTrackItem._syncAge()
                        }
                        Rectangle {
                            anchors.fill: parent
                            radius: toastDelegate._radius
                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.22)
                            Rectangle {
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: parent.width * Math.max(0, 1 - progTrackItem._age)
                                color: Theme.cPrimary
                                radius: parent.radius
                                Behavior on width {
                                    enabled: !toastDelegate._hov
                                    NumberAnimation { duration: 110; easing.type: Easing.Linear }
                                }
                            }
                        }
                    }

                    // Content
                    ColumnLayout {
                        id: cardInner
                        anchors { left:parent.left; right:parent.right; top:parent.top; leftMargin:14; rightMargin:10; topMargin:12 }
                        spacing: 6

                        // Header row
                        RowLayout { Layout.fillWidth:true; spacing:10
                            Item {
                                width: notif.category==="media.playing" ? 48 : 34
                                height: notif.category==="media.playing" ? 48 : 34
                                Rectangle { anchors.fill:parent; radius: notif.category==="media.playing" ? width/2 : 9
                                    color: notif.urgency>=2 ? Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.18)
                                        : Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.15) }
                                // Icon image
                                Item { id:toastIcImgWrap
                                    anchors { fill:parent; margins: notif.category==="media.playing" ? 0 : 4 }
                                    readonly property string _imgUrl: notif.iconPath ? "file://"+notif.iconPath : ""
                                    readonly property bool _useSwMedia: toastDelegate._sw && notif.category==="media.playing"
                                    visible: _useSwMedia ? (_imgUrl !== "" && swToastArtCanvas._ready) : (toastIcImg.status===Image.Ready)
                                    layer.enabled: !toastDelegate._sw && notif.category==="media.playing"
                                    layer.effect: (toastDelegate._sw || notif.category!=="media.playing") ? null : toastArtMaskEffect
                                    Component {
                                        id: toastArtMaskEffect
                                        MultiEffect { maskEnabled:true; maskSource:toastArtMask; maskThresholdMin:0.5; maskSpreadAtMin:1.0 }
                                    }
                                    Rectangle { id:toastArtMask; anchors.fill:parent; radius:99; color:"white"; opacity:0; layer.enabled:!toastDelegate._sw }
                                    Image { id:toastIcImg; anchors.fill:parent
                                        source: toastIcImgWrap._imgUrl
                                        visible: !toastIcImgWrap._useSwMedia
                                        fillMode:Image.PreserveAspectCrop; smooth:true; mipmap:true; cache:true }
                                    Canvas {
                                        id: swToastArtCanvas
                                        anchors.fill: parent
                                        visible: toastIcImgWrap._useSwMedia && toastIcImgWrap._imgUrl !== ""
                                        property string _src: ""
                                        property bool _ready: false
                                        function _sync() {
                                            const u = toastIcImgWrap._imgUrl
                                            if (!toastIcImgWrap._useSwMedia || !u) { _src = ""; _ready = false; return }
                                            if (_src !== u) {
                                                _src = u
                                                _ready = isImageLoaded(u)
                                                if (!_ready) loadImage(u)
                                            } else if (!_ready && isImageLoaded(u)) {
                                                _ready = true
                                            }
                                            if (_ready) Qt.callLater(requestPaint)
                                        }
                                        Component.onCompleted: _sync()
                                        onVisibleChanged: _sync()
                                        onWidthChanged: _sync()
                                        onImageLoaded: {
                                            if (_src && isImageLoaded(_src)) {
                                                _ready = true
                                                Qt.callLater(requestPaint)
                                            }
                                        }
                                        Connections {
                                            target: toastIcImgWrap
                                            function on_ImgUrlChanged() { swToastArtCanvas._sync() }
                                        }
                                        onPaint: {
                                            const ctx = getContext("2d")
                                            ctx.reset()
                                            if (!_src || !isImageLoaded(_src) || width <= 0 || height <= 0) return
                                            const r = Math.min(width, height, 198) / 2
                                            ctx.beginPath(); ctx.arc(width/2, height/2, r, 0, Math.PI*2); ctx.closePath(); ctx.clip()
                                            ctx.drawImage(_src, 0, 0, width, height)
                                        }
                                    } }
                                // Fallback glyph
                                Text { anchors.centerIn:parent; visible:!toastIcImgWrap.visible
                                    text: NotificationsState.iconGlyph(notif)
                                    font.pixelSize: notif.category==="media.playing" ? 22 : 17
                                    font.family: Config.fontFamily
                                    color: notif.urgency>=2 ? Theme.cErr : Theme.cPrimary }
                                // Count badge
                                Rectangle { visible:(notif.count||1)>1
                                    anchors{right:parent.right;top:parent.top;rightMargin:-2;topMargin:-2}
                                    width:16;height:16;radius:8;color:Theme.cPrimary
                                    Text { anchors.centerIn:parent; text:notif.count||1; font.pixelSize:9; color:Theme.cOnPrimary; font.weight:Font.Bold } }
                            }
                            ColumnLayout { Layout.fillWidth:true; spacing:1
                                Text { Layout.fillWidth:true; text:notif.summary||notif.appName||"Notification"
                                    color:Config.wsPersistentColor; font.pixelSize:12; font.weight:Font.Medium; elide:Text.ElideRight }
                                Text { visible:notif.appName!=="" && notif.summary!==""; text:notif.appName
                                    color:Theme.cOnSurfVar; font.pixelSize:9; opacity:0.75 }
                            }
                            // Source-URL chip — opens the notification's site
                            // link in the default browser (xdg-open). Only
                            // rendered when notifUrl() resolves http(s).
                            Rectangle {
                                visible: !notif.isPrompt && NotificationsState.notifUrl(notif) !== ""
                                width:22;height:22;radius:6
                                color: toastLinkH.containsMouse ? Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.25) : "transparent"
                                Behavior on color { ColorAnimation{duration:80} }
                                Text { anchors.centerIn:parent; text:"󰖟"; font.pixelSize:11; font.family:Config.fontFamily
                                    color: toastLinkH.containsMouse ? Theme.cPrimary : Theme.cOnSurfVar }
                                MouseArea { id:toastLinkH; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor
                                    onClicked: NotificationsState.openUrl(notif) }
                            }
                            Rectangle { width:22;height:22;radius:6
                                color:dH.containsMouse ? Qt.rgba(Theme.cSurfHi.r,Theme.cSurfHi.g,Theme.cSurfHi.b,0.9) : "transparent"
                                Behavior on color { ColorAnimation{duration:80} }
                                Text { anchors.centerIn:parent; text:"×"; font.pixelSize:11; color:Theme.cOnSurfVar }
                                MouseArea { id:dH; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor
                                    onClicked: NotificationsState.dismissNotification(notif.id) }
                            }
                        }

                        // Body
                        Text { visible:(notif.body||"")!==""; Layout.fillWidth:true
                            text:notif.body||""; color:Theme.cOnSurfVar; font.pixelSize:11
                            wrapMode:Text.WordWrap; maximumLineCount:4; leftPadding:44 }

                        // Thumbnail for file-path icons
                        Image { id:toastThumb
                            property bool _isFp: (notif.icon||"").startsWith("/")||(notif.icon||"").startsWith("file://")
                            visible: _isFp && notif.category!=="media.playing" && !notif.isPrompt && status===Image.Ready
                            Layout.fillWidth:true; Layout.preferredHeight:Math.min(implicitHeight,180)
                            source: notif.iconPath?"file://"+notif.iconPath:""
                            fillMode:Image.PreserveAspectFit; smooth:true; mipmap:true
                            layer.enabled:!toastDelegate._sw
                            layer.effect:toastDelegate._sw ? null : toastThumbMaskEffect
                            Component {
                                id: toastThumbMaskEffect
                                MultiEffect { maskEnabled:true; maskSource:thumbMask; maskThresholdMin:0.5; maskSpreadAtMin:1.0 }
                            }
                            Rectangle { id:thumbMask; anchors.fill:parent; radius:8; color:"white"; opacity:0; layer.enabled:!toastDelegate._sw }
                        }

                        // BT Pair Confirm
                        ColumnLayout { visible:notif.isPrompt && notif.promptType==="pair_confirm"
                            Layout.fillWidth:true; spacing:8; Layout.leftMargin:44
                            Rectangle { Layout.alignment:Qt.AlignLeft; height:40; radius:10; implicitWidth:pkT.implicitWidth+32
                                color:Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.12)
                                border.width:1; border.color:Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.5)
                                Text { id:pkT; anchors.centerIn:parent; text:notif.promptPasskey||"------"
                                    color:Theme.cPrimary; font.pixelSize:22; font.weight:Font.Bold; font.letterSpacing:7 } }
                            Text { text:"Confirm this passkey appears on the device"
                                color:Theme.cOnSurfVar; font.pixelSize:10; font.italic:true }
                            RowLayout { spacing:8
                                Rectangle { height:32; implicitWidth:88; radius:8
                                    color:pcA.containsMouse ? Theme.cPrimary : Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.85)
                                    Behavior on color { ColorAnimation{duration:100} }
                                    Text { anchors.centerIn:parent; text:"󰄬  Accept"; color:Theme.cOnPrim; font.pixelSize:11
                                        font.family:Config.fontFamily; font.weight:Font.Medium }
                                    MouseArea { id:pcA; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor
                                        onClicked: {
                                            NotificationsState.resolvePrompt(notif,"accept_pair "+notif.promptMac)
                                            NotificationsState.addNotification({summary:"Bluetooth",body:"Paired with "+notif.promptName,icon:"bluetooth",urgency:1,category:"bt"})
                                        } } }
                                Rectangle { height:32; implicitWidth:80; radius:8
                                    color:pcR.containsMouse ? Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.85) : Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.15)
                                    border.width:1; border.color:Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.5)
                                    Behavior on color { ColorAnimation{duration:100} }
                                    Text { anchors.centerIn:parent; text:"×  Reject"; color:pcR.containsMouse?Theme.cOnPrim:Theme.cErr; font.pixelSize:11 }
                                    MouseArea { id:pcR; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor
                                        onClicked: NotificationsState.resolvePrompt(notif,"reject_pair "+notif.promptMac) } } } }

                        // BT Authorize
                        RowLayout { visible:notif.isPrompt && notif.promptType==="pair_authorize"
                            Layout.fillWidth:true; spacing:8; Layout.leftMargin:44
                            Rectangle { height:32; implicitWidth:80; radius:8
                                color:paA.containsMouse ? Theme.cPrimary : Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.85)
                                Behavior on color { ColorAnimation{duration:100} }
                                Text { anchors.centerIn:parent; text:"󰄬  Pair"; color:Theme.cOnPrim; font.pixelSize:11
                                    font.family:Config.fontFamily; font.weight:Font.Medium }
                                MouseArea { id:paA; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor
                                    onClicked: {
                                        NotificationsState.resolvePrompt(notif,"accept_pair "+notif.promptMac)
                                        NotificationsState.addNotification({summary:"Bluetooth",body:"Paired with "+notif.promptName,icon:"bluetooth",urgency:1,category:"bt"})
                                    } } }
                            Rectangle { height:32; implicitWidth:80; radius:8
                                color:paR.containsMouse ? Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.85) : Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.15)
                                border.width:1; border.color:Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.5)
                                Behavior on color { ColorAnimation{duration:100} }
                                Text { anchors.centerIn:parent; text:"Reject"; color:paR.containsMouse?Theme.cOnPrim:Theme.cErr; font.pixelSize:11 }
                                MouseArea { id:paR; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor
                                    onClicked: NotificationsState.resolvePrompt(notif,"reject_pair "+notif.promptMac) } } }

                        // BT PIN
                        ColumnLayout { visible:notif.isPrompt && notif.promptType==="pair_pin"
                            Layout.fillWidth:true; spacing:8; Layout.leftMargin:44
                            RowLayout { spacing:8
                                Rectangle { height:34; Layout.preferredWidth:160; radius:8
                                    color:Qt.rgba(Theme.cSurfHi.r,Theme.cSurfHi.g,Theme.cSurfHi.b,0.8)
                                    border.width:1
                                    border.color:pinIn.activeFocus?Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.7):Qt.rgba(Theme.cOutVar.r,Theme.cOutVar.g,Theme.cOutVar.b,0.5)
                                    TextInput {
                                        id:pinIn
                                        anchors{fill:parent;margins:8}
                                        color:Theme.cOnSurf
                                        font.pixelSize:15
                                        font.letterSpacing:4
                                        inputMethodHints:Qt.ImhDigitsOnly
                                        onAccepted: { if(text.length>0) NotificationsState.resolvePrompt(notif,"pin_pair "+notif.promptMac+" "+text) } }
                                    Text { anchors.centerIn:pinIn; text:"PIN"; color:Qt.rgba(Theme.cOnSurfVar.r,Theme.cOnSurfVar.g,Theme.cOnSurfVar.b,0.45); font.pixelSize:13
                                        visible:pinIn.text.length===0 && !pinIn.activeFocus }
                                    Component.onCompleted: pinIn.forceActiveFocus() }
                                Rectangle { height:34; width:52; radius:8
                                    color:pOk.containsMouse?Theme.cPrimary:Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.85)
                                    Behavior on color{ColorAnimation{duration:100}}
                                    Text { anchors.centerIn:parent; text:"OK"; color:Theme.cOnPrim; font.pixelSize:12; font.weight:Font.Bold }
                                    MouseArea { id:pOk; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor
                                        onClicked: { if(pinIn.text.length>0) NotificationsState.resolvePrompt(notif,"pin_pair "+notif.promptMac+" "+pinIn.text) } } }
                                Rectangle { height:34; width:64; radius:8; color:Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.15); border.width:1; border.color:Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.4)
                                    Text { anchors.centerIn:parent; text:"Cancel"; color:Theme.cErr; font.pixelSize:11 }
                                    MouseArea { anchors.fill:parent; cursorShape:Qt.PointingHandCursor
                                        onClicked: NotificationsState.resolvePrompt(notif,"reject_pair "+notif.promptMac) } } } }

                        // File transfer
                        RowLayout { visible:notif.isPrompt && notif.promptType==="file_accept"
                            Layout.fillWidth:true; spacing:8; Layout.leftMargin:44
                            Rectangle { height:32; implicitWidth:100; radius:8
                                color:faA.containsMouse ? Theme.cPrimary : Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.85)
                                Behavior on color{ColorAnimation{duration:100}}
                                Text { anchors.centerIn:parent; text:"󰇚  Accept"; color:Theme.cOnPrim; font.pixelSize:11
                                    font.family:Config.fontFamily; font.weight:Font.Medium }
                                MouseArea { id:faA; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor
                                    onClicked: {
                                        if(!notif) return
                                        var fname = notif.promptFilename || "file"
                                        var fsize = notif.promptSize || ""
                                        var transfer = notif.promptTransfer || ""
                                        NotificationsState.resolvePrompt(notif,"accept_file "+transfer)
                                        NotificationsState.addNotification({summary:"Receiving file…",body:fname+(fsize?" ("+fsize+")":""),icon:"bluetooth",urgency:1,category:"bt"})
                                    } } }
                            Rectangle { height:32; implicitWidth:80; radius:8
                                color:faR.containsMouse ? Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.85) : Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.15)
                                border.width:1; border.color:Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.5)
                                Behavior on color{ColorAnimation{duration:100}}
                                Text { anchors.centerIn:parent; text:"Decline"; color:faR.containsMouse?Theme.cOnPrim:Theme.cErr; font.pixelSize:11 }
                                MouseArea { id:faR; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor
                                    onClicked: { if(!notif) return; NotificationsState.resolvePrompt(notif,"reject_file "+notif.promptTransfer) } } }
                            Text { visible:(notif.promptSize||"")!==""; text:notif.promptSize||""; color:Theme.cOnSurfVar; font.pixelSize:10 } }

                        // Action buttons
                        Flow { visible:(notif.actions||[]).length>0 && !notif.isPrompt
                            Layout.fillWidth:true; spacing:6; leftPadding:44
                            Repeater { model:notif.actions||[]
                                delegate: Rectangle { required property var modelData
                                    visible: modelData.key!=="default"
                                    height:26; implicitWidth:aLbl.implicitWidth+16; radius:8
                                    color:aH.containsMouse?Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.22):Qt.rgba(Theme.cSurfHi.r,Theme.cSurfHi.g,Theme.cSurfHi.b,0.7)
                                    border.width:1; border.color:Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.35)
                                    Behavior on color{ColorAnimation{duration:80}}
                                    Text { id:aLbl; anchors.centerIn:parent; text:modelData.label||modelData.key||""; color:Config.wsPersistentColor ; font.pixelSize:10 }
                                    MouseArea { id:aH; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor
                                        onClicked: { NotificationsState.invokeAction(notif,modelData.key); NotificationsState.dismissNotification(notif.id) } } } } }
                        Item { height:2 }
                    }

                    MouseArea { id:toastMA; anchors.fill:parent; hoverEnabled:true; z:-1
                        acceptedButtons:Qt.LeftButton|Qt.RightButton
                        onClicked:function(e) {
                            if (notif.isPrompt) return
                            if (e.button===Qt.LeftButton) {
                                if (notif.urgency < 2)
                                    NotificationsState.redirectNotification(notif)
                                NotificationsState.dismissNotification(notif.id)
                            } else NotificationsState.dismissNotification(notif.id)
                        }
                    }
                    // Swipe to dismiss
                    WheelHandler {
                        onWheel:function(ev) {
                            if (notif.isPrompt) { ev.accepted=false; return }
                            const px=ev.pixelDelta.x!==0?ev.pixelDelta.x:-(ev.angleDelta.x/8.0)
                            const py=ev.pixelDelta.y!==0?ev.pixelDelta.y:-(ev.angleDelta.y/8.0)
                            const hm=Math.abs(px), vm=Math.abs(py)
                            if (hm<2||vm>hm*0.8) { ev.accepted=false; return }
                            ev.accepted=true; _swipeLock=true
                            _swipeX=Math.max(-width*1.3, Math.min(width*1.3, _swipeX+px))
                            toastSwipeIdle.restart()
                            if (Math.abs(_swipeX)>=width*0.70) _commitDismiss()
                        }
                    }
                }
        }
    }

    // ═══════════════════════════════════════════════════════════════════
    //  HISTORY PANEL
    // ═══════════════════════════════════════════════════════════════════
    PanelWindow {
        id: historyWindow
        // ── Deferred-destroy animation pattern ──────────────────────────────
        property bool _stateVisible: NotificationsState.historyVisible
        Timer { id: _histExitDelay; interval: 220; repeat: false }
        visible: (_stateVisible || _histExitDelay.running) && !((Config.barMode === "fixed" && Config.fixedFusedPanels) && FusedPopups.fullscreen)
        on_StateVisibleChanged: { if (!_stateVisible) _histExitDelay.restart() }
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "quickshell:notifications:history"
        WlrLayershell.layer: FusedPopups.surfaceLayer
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand

        readonly property bool  _barAtBottom: Config.barPosition === "bottom"
        readonly property bool  _fused: Config.barMode === "fixed" && Config.fixedFusedPanels
        readonly property real  _panelMargin: _fused ? Config.shellArmThickness : Config.barMode === "fixed" ? (Config.shellArmThickness + 4) : Config.barMode === "shell" ? Config.popupSideMargin : Config.popupSideMargin * 2
        readonly property real  _panelRadius: Config.barMode === "island" ? Config.islandRadius : Config.barRadius
        readonly property real _barGap: _fused
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + FusedPopups.barEdgeGap)
            : Config.barMode === "fixed"
                ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
                : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginTop) : Config.outerMarginTop) + Config.barHeight + 4)
        readonly property real _barGapBot: _fused
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + FusedPopups.barEdgeGap)
            : Config.barMode === "fixed"
                ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
                : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginBottom) : Config.outerMarginBottom) + Config.barHeight + 4)

        // ── Dynamic extent: how far the card list may reach ──────────────────
        // The surface hangs off the bar edge and runs to the opposite screen
        // edge, so the room the panel can take is that span minus whatever the
        // OTHER layer surfaces already claim on the free end, less a gap sized
        // to the panel's own corner (see _freeEndGap below).
        // Deliberately NOT an exclusive zone: this window is also the full
        // screen click-outside backdrop (ExclusionMode.Ignore, anchors on all
        // four edges), so ExclusionMode.Normal would hand hyprland a
        // screen-sized reservation the moment history opens and reflow every
        // window. Bar.qml/DockWindow.qml also record that hyprland ignores
        // Normal + an explicit exclusiveZone for these surfaces, so the zone
        // route could not have been relied on regardless. The claims below are
        // mirrored from the windows that make them: shellResTop/shellResBottom
        // in Bar.qml reserve shellArmThickness on their edge in shell/fixed
        // modes, and DockWindow reserves its island thickness plus its screen
        // margin (skipped while auto-hide is on, since it then unmaps itself).
        readonly property bool _verticalBar: Config.barPosition === "top" || Config.barPosition === "bottom"
        readonly property bool _freeEndBottom: !_barAtBottom
        readonly property real _armOther: (Config.barMode === "shell" || Config.barMode === "fixed")
                                          ? Config.shellArmThickness : 0
        readonly property real _dockOther: (Config.dockVisible && !Config.dockAutoHide
                                            && Config.dockPosition === (_freeEndBottom ? "bottom" : "top"))
                                           ? (Config.dockIconSize + 2 * Config.dockPadding
                                              + 2 * Config.dockInnerPadding + Config.dockMargin)
                                           : 0
        // Radius the panel actually shows on its FREE end (the edge away from the
        // bar). Both free-end corners resolve to 20 in every mode: the
        // shellInnerRadius corners of the fused/combo shapes only ever land on the
        // bar-anchored edge, and the other one stays square. Mirrors the radii set
        // on histPanel below -- keep the two in step if those ever change.
        readonly property real _freeEndRadius: 20
        // Measuring only 2px from a ROUNDED free end parks the neighbouring
        // shell's straight edge against the panel's arc: across the last radius the
        // panel curves inward, so the two read as slightly detached (clearest with
        // the bar at the bottom, where the panel grows up toward the top arm). The
        // gap therefore starts where the panel's edge stops being straight, which is
        // exactly one free-end radius, so the curve never eats into the clearance.
        readonly property real _freeEndGap: _freeEndRadius
        readonly property real _maxPanelH: {
            if (!_verticalBar) return 540          // side bars: keep the capped panel
            const sh = screen ? screen.height : 1080
            const gap = _barAtBottom ? _barGapBot : _barGap   // the anchored edge, already outside the surface
            // Both claims are measured INWARD from the same free edge, and the
            // bottom shell arm sits inside the dock's own band (each reserves from
            // the edge, so hyprland stacks them) — so the constraint is whichever
            // reaches furthest, never their sum.
            const inset = Math.max(_armOther, _dockOther) + 16 + _freeEndGap
            return Math.max(220, sh - gap - inset)
        }

    	// StartMenu-style backdrop: full width, single bar-edge anchor, tall
    	// enough to reach the far screen edge so the z:-1 backdrop catches a click
    	// anywhere. A single vertical anchor (not top+bottom) keeps the surface a
    	// constant height so it never stretches when the bar position toggles.
    	anchors {
            top:    !_barAtBottom
            bottom:  _barAtBottom
            left:   true
            right:  true
    	}
    	margins {
            top:    _barAtBottom ? 0 : _barGap
            bottom: _barAtBottom ? _barGapBot : 0
            left:  0
    	}
        implicitHeight: (screen ? screen.height : 1080)
        implicitWidth: 388
        color: "transparent"

        Connections {
            target: (typeof HyprlandFocusedClient !== "undefined") ? HyprlandFocusedClient : null
            ignoreUnknownSignals: true
            function onAddressChanged() { NotificationsState.historyVisible = false }
        }

        // Click-outside dismiss (StartMenu-style backdrop). The card paints on
        // top (z >= 0) so clicks on its controls are never intercepted.
        MouseArea { anchors.fill: parent; z: -1; onClicked: NotificationsState.historyVisible = false }

        Rectangle {
            id: histPanel
            anchors {
                left: parent.left
                leftMargin: historyWindow._panelMargin
            }
            y: historyWindow._barAtBottom ? (parent.height - height) : 0
            width: 380
            // Grows with the list up to the free screen end (see _maxPanelH),
            // instead of stopping at a fixed 540 and scrolling there.
            height: Math.min(histScrollContent.implicitHeight + 76, historyWindow._maxPanelH)
            clip: true
            Behavior on height { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            color: historyWindow._fused ? "transparent" : (Config.barRectBgStyle === "gradient" ? "transparent" : Theme.blurBackground)
            //radius: historyWindow._panelRadius
            topLeftRadius:     historyWindow._fused ? 0 : 20
            topRightRadius:    (historyWindow._fused && !historyWindow._barAtBottom) ? Config.shellInnerRadius : 20
            bottomLeftRadius:  historyWindow._fused ? 0 : 20
            bottomRightRadius: (historyWindow._fused && historyWindow._barAtBottom)  ? Config.shellInnerRadius : 20
            border.width: historyWindow._fused ? 0 : Config.barBorderWidth
            border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                          Config.barBorderColor.b, Config.barBorderAlpha)

            Rectangle {
                anchors { fill: parent; margins: parent.border.width }
                radius: 20
                visible: !historyWindow._fused && Config.barRectBgStyle === "gradient"
                z: -1
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: Theme.cScrim }
                    GradientStop { position: 0.5; color: Theme.cInversePrimary }
                    GradientStop { position: 1.0; color: Theme.cScrim }
                }
            }

            function _syncFused() {
                const on = historyWindow._fused && NotificationsState.historyVisible
                FusedPopups.set("notif", "left", on, historyWindow._panelMargin, width, height)
            }
            onWidthChanged: _syncFused()
            onHeightChanged: _syncFused()
            Connections {
                target: historyWindow
                function on_FusedChanged() { histPanel._syncFused() }
            }
            Connections {
                target: NotificationsState
                function onHistoryVisibleChanged() { histPanel._syncFused() }
            }
            Connections {
                target: FusedPopups
                function onClosedByFusion(id) { if (id === "notif") NotificationsState.historyVisible = false }
            }
            transform: Translate {
                y: historyWindow._fused ? (1.0 - histPanel._fuseProg) * (historyWindow._barAtBottom ? 12 : -12) : 0
            }
            Component.onCompleted: _syncFused()
            Component.onDestruction: FusedPopups.set("notif", "left", false, 0, 0, 0)
            // Fused: opacity and slide follow the backdrop's own progress, and
            // the scale pop is dropped while fused because the shell never
            // scales — a 0.92→1.0 animation has nothing to stay in step with.
            readonly property real _fuseProg: historyWindow._fused ? FusedPopups.shapeProgress("notif") : 1.0
            opacity: historyWindow._fused ? histPanel._fuseProg : (historyWindow._stateVisible ? 1.0 : 0.0)
            scale: historyWindow._fused ? 1.0 : (historyWindow._stateVisible ? 1.0 : 0.92)
            transformOrigin: historyWindow._barAtBottom ? Item.BottomLeft : Item.TopLeft
            Behavior on opacity { enabled: !historyWindow._fused; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            Behavior on scale   { enabled: !historyWindow._fused; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            Keys.onEscapePressed: NotificationsState.historyVisible = false
            focus: true
            Connections {
                target: NotificationsState
                function onHistoryVisibleChanged() {
                    if (NotificationsState.historyVisible) histPanel.forceActiveFocus()
                }
            }

            // Header
            RowLayout {
                id: histHeader
                anchors { top:parent.top; left:parent.left; right:parent.right; margins:16 }
                spacing: 8
                Rectangle { id:dndBtn; height:28; width:28; radius:8
                    color:dndBtnMA.containsMouse ? Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.18)
                        : NotificationsState.dndEnabled ? Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.14) : "transparent"
                    border.width:1; border.color:NotificationsState.dndEnabled ? Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.50)
                        : Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.40)
                    Behavior on color { ColorAnimation{duration:100} }
                    Text { anchors.centerIn:parent
                        text:NotificationsState._waybarIconGlyph(NotificationsState._waybarIconKey())
                        font.pixelSize:15; font.family:Config.fontFamily
                        color:NotificationsState.dndEnabled ? Theme.cErr : Theme.cPrimary
                        Behavior on color{ColorAnimation{duration:120}} }
                    MouseArea { id:dndBtnMA; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor
                        onClicked:NotificationsState.dndEnabled=!NotificationsState.dndEnabled } }
                Text { text:NotificationsState.dndEnabled?"Do Not Disturb":"Notifications"
                    color:NotificationsState.dndEnabled?Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.85):Theme.cOnSurf
                    font.pixelSize:14; font.weight:Font.Medium; font.family:Config.fontFamily
                    Layout.fillWidth:true; Behavior on color{ColorAnimation{duration:120}} }
                Rectangle { width:8;height:8;radius:4
                    color:NotificationsState.btAgentReady?Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.9):Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.7) }
                Item { width:2 }
                Rectangle { height:24; implicitWidth:clrLbl.implicitWidth+16; radius:8
                    color:clrH.containsMouse?Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.18):Qt.rgba(Theme.cSurfHi.r,Theme.cSurfHi.g,Theme.cSurfHi.b,0.6)
                    border.width:1
                    border.color:clrH.containsMouse?Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.85):Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.55)
                    Behavior on color{ColorAnimation{duration:100}}
                    Behavior on border.color{ColorAnimation{duration:100}}
                    Text { id:clrLbl; anchors.centerIn:parent; text:"Clear all"; color:clrH.containsMouse?Theme.cErr:Theme.cOnSurfVar; font.pixelSize:11
                        Behavior on color{ColorAnimation{duration:100}} }
                    MouseArea { id:clrH; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor; onClicked:NotificationsState.clearHistory() } }
            }

            Rectangle { id:histDivider
                anchors{top:histHeader.bottom;topMargin:8;left:parent.left;right:parent.right;leftMargin:16;rightMargin:16}
                height:1; color:Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16) }

            // Mask source for the rounded scroll viewport (see histFlickable below).
            // It has to be a SIBLING of the flickable rather than a child: a Flickable's
            // default property is its content, so a child would scroll with the list and
            // feed contentHeight. opacity 0 keeps it invisible; layer.enabled is what
            // turns it into the texture MultiEffect samples.
            Rectangle {
                id: histFlickMask
                readonly property bool _sw: GraphicsInfo.api === GraphicsInfo.Software
                anchors.fill: histFlickable
                radius: histFlickable._cardRadius
                color: "white"
                opacity: 0
                layer.enabled: !_sw
            }

            Flickable {
                id: histFlickable
                // One source of truth for the viewport curve and the card curve,
                // so a radius change cannot leave the two edges mismatched.
                readonly property real _cardRadius: 12
                anchors {
                    top: histDivider.bottom
                    topMargin: 8
                    left: parent.left
                    right: parent.right
                    bottom: parent.bottom
                    leftMargin: 10
                    rightMargin: 10
                    bottomMargin: 10
                }
                clip: true
                contentHeight: histScrollContent.implicitHeight
                flickableDirection: Flickable.VerticalFlick
                boundsBehavior: Flickable.StopAtBounds
                // Round the scroll viewport like the cards inside it. Item.clip
                // only ever clips to a bounding RECTANGLE, so the corners come from
                // a layer mask instead — the same idiom the toast cards above use.
                // Without it a card passing out of view got sliced with a hard 90°
                // corner against the panel's own rounded frame.
                layer.enabled: !histFlickMask._sw
                layer.effect: histFlickMask._sw ? null : histFlickMaskEffect
                Component {
                    id: histFlickMaskEffect
                    MultiEffect {
                        maskEnabled: true; maskSource: histFlickMask
                        maskThresholdMin: 0.5; maskSpreadAtMin: 1.0
                    }
                }
                ScrollBar.vertical: ScrollBar {
                    // Only consider the panel "full" once its Behavior-animated height
                    // has actually settled at the current cap. The cap is dynamic (it
                    // tracks the screen height, the bar edge gap and the opposite-edge
                    // layer claims), so it is read from historyWindow rather than
                    // compared to a constant. Comparing contentHeight to
                    // histFlickable.height directly is unreliable while expanding or
                    // collapsing a card, because histPanel.height animates via its own
                    // Behavior chasing histScrollContent.implicitHeight (which is itself
                    // animating via each card's Behavior on height) — the two lag each
                    // other, so contentHeight can transiently exceed height even when the
                    // panel isn't actually capped, producing a scrollbar that flashes and
                    // disappears.
                    readonly property bool _panelAtMax: histPanel.height >= historyWindow._maxPanelH - 0.5
                    policy: (_panelAtMax && histFlickable.contentHeight > histFlickable.height) ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
                    visible: _panelAtMax && histFlickable.contentHeight > histFlickable.height && size < 1.0
                    contentItem: Rectangle {
                        implicitWidth: 3
                        color: "transparent"
                        radius: 10
                    }
                    background: Rectangle { color: "transparent" }
                }
                ColumnLayout {
                    id: histScrollContent
                    width: parent.width
                    spacing: 5
                    Item { visible:NotificationsState.history.length===0; Layout.fillWidth:true; height:32
                        Text { anchors.centerIn:parent; text:"No notifications"; color:Theme.cOnSurfVar; font.pixelSize:12; font.italic:true } }
                    Repeater {
                        model: NotificationsState.history
                        delegate: Rectangle {
                            id: histCard
                            required property var modelData
                            readonly property var notif: modelData
                            property bool _exp: false
                            property real _swipeX: 0
                            property bool _dismissing: false
                            property bool _swipeLock: false
                            property var _flickable: histFlickable
                            // Unanswered prompts keep live controls here after the
                            // toast stack auto-hides when the panel opens.
                            readonly property bool _promptOpen: notif.isPrompt && !notif.promptResolved
                            // Binary accept/reject-style daemon action pairs get the
                            // same minimal circles; other action sets keep label pills.
                            readonly property var _choice: {
                                if (notif.isPrompt || notif.actionTaken) return null
                                const acts = (notif.actions || []).filter(function(a) { return a.key !== "default" })
                                if (acts.length !== 2) return null
                                const pos = /\b(accept|yes|confirm|allow|approve|agree|ok)\b/
                                const neg = /\b(reject|no|deny|cancel|decline|dismiss|ignore)\b/
                                let yes = null, no = null
                                for (let i = 0; i < acts.length; i++) {
                                    const t = ((acts[i].key || "") + " " + (acts[i].label || "")).toLowerCase()
                                    if (pos.test(t)) yes = acts[i].key
                                    else if (neg.test(t)) no = acts[i].key
                                }
                                return (yes !== null && no !== null) ? { yes: yes, no: no } : null
                            }
                            function _acceptChoice() {
                                if (notif.isPrompt) {
                                    if (notif.promptType === "pair_pin") {
                                        if (histPinIn.text.length > 0)
                                            NotificationsState.resolvePrompt(notif, "pin_pair " + notif.promptMac + " " + histPinIn.text)
                                        return
                                    }
                                    if (notif.promptType === "file_accept") {
                                        NotificationsState.resolvePrompt(notif, "accept_file " + (notif.promptTransfer || ""))
                                        NotificationsState.addNotification({ summary: "Receiving file…",
                                            body: (notif.promptFilename || "file") + (notif.promptSize ? " (" + notif.promptSize + ")" : ""),
                                            icon: "bluetooth", urgency: 1, category: "bt" })
                                        return
                                    }
                                    NotificationsState.resolvePrompt(notif, "accept_pair " + notif.promptMac)
                                    NotificationsState.addNotification({ summary: "Bluetooth", body: "Paired with " + notif.promptName,
                                        icon: "bluetooth", urgency: 1, category: "bt" })
                                    return
                                }
                                if (_choice) {
                                    NotificationsState.invokeAction(notif, _choice.yes)
                                    NotificationsState.markActionTaken(notif.id)
                                }
                            }
                            function _rejectChoice() {
                                if (notif.isPrompt) {
                                    const cmd = notif.promptType === "file_accept"
                                        ? "reject_file " + (notif.promptTransfer || "")
                                        : "reject_pair " + notif.promptMac
                                    NotificationsState.resolvePrompt(notif, cmd)
                                    return
                                }
                                if (_choice) {
                                    NotificationsState.invokeAction(notif, _choice.no)
                                    NotificationsState.markActionTaken(notif.id)
                                }
                            }

                            radius: histFlickable._cardRadius
                            Layout.fillWidth: true
                            clip: true
                            height: _dismissing ? 0 : (hcBody.implicitHeight + 20)
                            Layout.preferredHeight: height
                            color: hcMA.containsMouse ? Qt.rgba(Theme.cSurfMid.r,Theme.cSurfMid.g,Theme.cSurfMid.b,0.8)
                                : Qt.rgba(Theme.cSurfMid.r,Theme.cSurfMid.g,Theme.cSurfMid.b,0.5)
                            border.width: 1
                            border.color: notif.urgency>=2 ? Qt.rgba(Theme.cErr.r,Theme.cErr.g,Theme.cErr.b,0.35)
                                : Qt.rgba(Theme.cOutVar.r,Theme.cOutVar.g,Theme.cOutVar.b,0.25)
                            Behavior on color { ColorAnimation { duration: 100 } }
                            Behavior on height { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

                            // Fade + slide in when newly added to history
                            property real _entryP: 0
                            opacity: (_dismissing ? 0 : _entryP) * (1.0 - Math.min(Math.abs(_swipeX)/160, 0.55))
                            Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                            NumberAnimation on _entryP { from: 0; to: 1; duration: 200; easing.type: Easing.OutCubic; running: true }
                            x: _swipeX
                            Behavior on _swipeX { enabled: !_swipeLock; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

                            Timer {
                                id: histDismissTimer
                                interval: 200
                                repeat: false
                                onTriggered: {
                                    NotificationsState.history = NotificationsState.history.filter(function(n){ return n.id !== notif.id })
                                }
                            }

                            function _commitDismiss() {
                                if (_dismissing) return
                                _dismissing = true
                                const dir = _swipeX >= 0 ? 1 : -1
                                _swipeX = dir * (width + 40)
                                histDismissTimer.restart()
                            }
                            function _endGesture() {
                                _swipeLock = false
                                _flickable.interactive = true
                                if (_dismissing) return
                                if (Math.abs(_swipeX) >= width * 0.35) _commitDismiss()
                                else _swipeX = 0
                            }
                            Timer { id: swipeIdleTimer; interval: 200; repeat: false; onTriggered: _endGesture() }
                            WheelHandler { onWheel: function(ev){
                                const px = ev.pixelDelta.x !== 0 ? ev.pixelDelta.x : -(ev.angleDelta.x / 8.0)
                                const py = ev.pixelDelta.y !== 0 ? ev.pixelDelta.y : -(ev.angleDelta.y / 8.0)
                                const hm = Math.abs(px), vm = Math.abs(py)
                                if (hm < 2 || vm > hm * 0.8) { ev.accepted = false; return }
                                ev.accepted = true; _flickable.interactive = false; _swipeLock = true
                                _swipeX = Math.max(-width * 1.3, Math.min(width * 1.3, _swipeX + px))
                                swipeIdleTimer.restart()
                                if (Math.abs(_swipeX) >= width * 0.70) _commitDismiss()
                            }}

                            ColumnLayout { id: hcBody
                                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 10 }
                                spacing: 4
                                RowLayout { Layout.fillWidth: true; spacing: 8
                                    Rectangle { width: 6; height: 6; radius: 3; Layout.alignment: Qt.AlignVCenter
                                        color: notif.urgency>=2 ? Theme.cErr : notif.category==="bt" ? Theme.cPrimary : Qt.rgba(Theme.cOnSurfVar.r,Theme.cOnSurfVar.g,Theme.cOnSurfVar.b,0.5) }
                                    Item { id: hcIcWrap; width: 20; height: 20
                                        readonly property string _imgUrl: { const ic = notif.icon || ""; if (ic.startsWith("/") || ic.startsWith("file://")) return ""; return notif.iconPath ? "file://" + notif.iconPath : "" }
                                        readonly property bool _useSwMedia: histFlickMask._sw && notif.category === "media.playing"
                                        Image { id: hcIcImg
                                            anchors { fill: parent; margins: notif.category==="media.playing" ? 0 : 1 }
                                            source: hcIcWrap._imgUrl
                                            fillMode: notif.category==="media.playing" ? Image.PreserveAspectCrop : Image.PreserveAspectFit; smooth: true; mipmap: true; visible: !hcIcWrap._useSwMedia && status === Image.Ready; cache: true
                                            layer.enabled: !histFlickMask._sw && notif.category === "media.playing"
                                            layer.effect: (histFlickMask._sw || notif.category !== "media.playing") ? null : hcArtMaskEffect
                                            Component {
                                                id: hcArtMaskEffect
                                                MultiEffect { maskEnabled: true; maskSource: hcArtMask; maskThresholdMin: 0.5; maskSpreadAtMin: 1.0 }
                                            }
                                            Rectangle { id: hcArtMask; anchors.fill: parent; radius: 99; color: "white"; opacity: 0; layer.enabled: !histFlickMask._sw } }
                                        Canvas {
                                            id: swHcArtCanvas
                                            anchors.fill: parent
                                            visible: hcIcWrap._useSwMedia && hcIcWrap._imgUrl !== ""
                                            property string _src: ""
                                            property bool _ready: false
                                            function _sync() {
                                                const u = hcIcWrap._imgUrl
                                                if (!hcIcWrap._useSwMedia || !u) { _src = ""; _ready = false; return }
                                                if (_src !== u) {
                                                    _src = u
                                                    _ready = isImageLoaded(u)
                                                    if (!_ready) loadImage(u)
                                                } else if (!_ready && isImageLoaded(u)) {
                                                    _ready = true
                                                }
                                                if (_ready) Qt.callLater(requestPaint)
                                            }
                                            Component.onCompleted: _sync()
                                            onAvailableChanged: if (available) _sync()
                                            onVisibleChanged: if (visible) _sync()
                                            onWidthChanged: _sync()
                                            Connections {
                                                target: historyWindow
                                                function onVisibleChanged() {
                                                    if (historyWindow.visible) swHcArtCanvas._sync()
                                                }
                                            }
                                            onImageLoaded: {
                                                if (_src && isImageLoaded(_src)) {
                                                    _ready = true
                                                    Qt.callLater(requestPaint)
                                                }
                                            }
                                            Connections {
                                                target: hcIcWrap
                                                function on_ImgUrlChanged() { swHcArtCanvas._sync() }
                                            }
                                            onPaint: {
                                                const ctx = getContext("2d")
                                                ctx.reset()
                                                if (!_src || !isImageLoaded(_src) || width <= 0 || height <= 0) return
                                                const r = Math.min(width, height, 198) / 2
                                                ctx.beginPath(); ctx.arc(width/2, height/2, r, 0, Math.PI*2); ctx.closePath(); ctx.clip()
                                                ctx.drawImage(_src, 0, 0, width, height)
                                            }
                                        }
                                        Text { anchors.centerIn: parent; visible: hcIcWrap._useSwMedia ? (hcIcWrap._imgUrl === "" || !swHcArtCanvas._ready) : !hcIcImg.visible; text: NotificationsState.iconGlyph(notif); font.pixelSize: 12; font.family: Config.fontFamily; color: notif.urgency>=2 ? Theme.cErr : Theme.cOnSurfVar }
                                    }
                                    ColumnLayout { Layout.fillWidth: true; spacing: 0
                                        RowLayout { Text { Layout.fillWidth: true; text: notif.summary || notif.appName || "Notification"; color: Config.wsPersistentColor; font.pixelSize: 11; font.weight: Font.Medium; elide: Text.ElideRight }
                                            Rectangle { visible: (notif.count || 1) > 1; height: 16; implicitWidth: cntT.implicitWidth + 10; radius: 8; color: Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.25); border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.4)
                                                Text { id: cntT; anchors.centerIn: parent; text: "×" + (notif.count || 1); font.pixelSize: 9; color: Theme.cPrimary }
                                            }
                                        }
                                        Text { visible: notif.appName !== "" && notif.summary !== ""; text: notif.appName; color: Theme.cOnSurfVar; font.pixelSize: 9; opacity: 0.7 }
                                    }
                                    Text { text: { const d = new Date(notif.timestamp), now = new Date(); const dm = Math.floor((now - d) / 60000); if (dm < 1) return "now"; if (dm < 60) return dm + "m"; const dh = Math.floor(dm / 60); if (dh < 24) return dh + "h"; return d.toLocaleDateString(undefined, { month: "short", day: "numeric" }) }
                                        color: Theme.cOnSurfVar; font.pixelSize: 9; opacity: 0.65; Layout.alignment: Qt.AlignVCenter }
                                    // Source-URL chip — history parity with the toast
                                    Rectangle { visible: NotificationsState.notifUrl(notif) !== ""
                                        width:18;height:18;radius:5; Layout.alignment: Qt.AlignVCenter
                                        color: hcLinkH.containsMouse ? Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.25) : "transparent"
                                        Behavior on color { ColorAnimation { duration: 80 } }
                                        Text { anchors.centerIn: parent; text: "󰖟"; font.pixelSize: 9; font.family: Config.fontFamily
                                            color: hcLinkH.containsMouse ? Theme.cPrimary : Theme.cOnSurfVar; opacity: 0.8 }
                                        MouseArea { id:hcLinkH; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                            onClicked: NotificationsState.openUrl(notif) } }
                                    Text { visible: (notif.body || "") !== "" || ((notif.actions || []).length > 0 && histCard._choice === null)
                                        text: _exp ? "󰅃" : "󰅀"; font.pixelSize: 10; font.family: Config.fontFamily; color: Theme.cOnSurfVar; opacity: 0.8; Layout.alignment: Qt.AlignVCenter
                                        MouseArea { anchors.fill: parent; anchors.margins: -4; cursorShape: Qt.PointingHandCursor; onClicked: _exp = !_exp } }
                                    Rectangle { width: 18; height: 18; radius: 5; color: hcDH.containsMouse ? Qt.rgba(Theme.cSurfHi.r,Theme.cSurfHi.g,Theme.cSurfHi.b,0.9) : "transparent"; Behavior on color { ColorAnimation { duration: 80 } }
                                        Text { anchors.centerIn: parent; text: "×"; font.pixelSize: 9; color: Theme.cOnSurfVar; opacity: 0.7 }
                                        MouseArea { id: hcDH; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: histCard._commitDismiss() } }
                                }
                                // Live controls for unanswered prompts / binary choices:
                                // minimal Material circles (SurfaceTint fill, OnSecondary
                                // glyph, hover 0.75) so history stays actionable without
                                // the toast stack. PIN entry appears only while the
                                // request is still unanswered.
                                RowLayout {
                                    visible: histCard._promptOpen || histCard._choice !== null
                                    Layout.fillWidth: true; spacing: 6; Layout.leftMargin: 14
                                    Text { visible: notif.isPrompt && notif.promptType === "pair_confirm"
                                        text: notif.promptPasskey || "------"; color: Theme.cPrimary
                                        font.pixelSize: 13; font.weight: Font.Bold; font.letterSpacing: 3 }
                                    Rectangle { visible: notif.isPrompt && notif.promptType === "pair_pin"
                                        height: 24; Layout.preferredWidth: 110; radius: 12
                                        color: Qt.rgba(Theme.cSurfHi.r,Theme.cSurfHi.g,Theme.cSurfHi.b,0.8)
                                        border.width: 1
                                        border.color: histPinIn.activeFocus ? Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.7) : Qt.rgba(Theme.cOutVar.r,Theme.cOutVar.g,Theme.cOutVar.b,0.5)
                                        TextInput { id: histPinIn; anchors { fill: parent; margins: 6 }
                                            color: Theme.cOnSurf; font.pixelSize: 12; font.letterSpacing: 2
                                            inputMethodHints: Qt.ImhDigitsOnly
                                            onAccepted: histCard._acceptChoice() }
                                        Text { anchors.centerIn: parent; visible: histPinIn.text.length === 0 && !histPinIn.activeFocus
                                            text: "PIN"; color: Qt.rgba(Theme.cOnSurfVar.r,Theme.cOnSurfVar.g,Theme.cOnSurfVar.b,0.45); font.pixelSize: 10 } }
                                    Text { visible: notif.isPrompt && notif.promptType === "file_accept" && (notif.promptSize || "") !== ""
                                        text: notif.promptSize || ""; color: Theme.cOnSurfVar; font.pixelSize: 9 }
                                    Item { Layout.fillWidth: true }
                                    Rectangle { width: 22; height: 22; radius: 11
                                        color: hcYesH.containsMouse ? Qt.rgba(Theme.cSurfaceTint.r,Theme.cSurfaceTint.g,Theme.cSurfaceTint.b,0.75) : Theme.cSurfaceTint
                                        Behavior on color { ColorAnimation { duration: 80 } }
                                        Text { anchors.centerIn: parent; text: "󰄬"; font.pixelSize: 11; font.family: Config.fontFamily; color: Theme.cOnSecondary }
                                        MouseArea { id: hcYesH; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                            onClicked: histCard._acceptChoice() } }
                                    Rectangle { width: 22; height: 22; radius: 11
                                        color: hcNoH.containsMouse ? Qt.rgba(Theme.cSurfaceTint.r,Theme.cSurfaceTint.g,Theme.cSurfaceTint.b,0.75) : Theme.cSurfaceTint
                                        Behavior on color { ColorAnimation { duration: 80 } }
                                        Text { anchors.centerIn: parent; text: "󰅖"; font.pixelSize: 11; font.family: Config.fontFamily; color: Theme.cOnSecondary }
                                        MouseArea { id: hcNoH; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                            onClicked: histCard._rejectChoice() } }
                                }
                                ColumnLayout{visible:_exp;Layout.fillWidth:true;spacing:6
                                    Image{id:hcThumb
                                        property bool _isFp:(notif.icon||"").startsWith("/")||(notif.icon||"").startsWith("file://")
                                        visible:_isFp&&notif.category!=="media.playing"&&status===Image.Ready
                                        Layout.fillWidth:true;Layout.preferredHeight:Math.min(implicitHeight,160)
                                        source:notif.iconPath?"file://"+notif.iconPath:"";fillMode:Image.PreserveAspectFit;smooth:true;mipmap:true
                                        layer.enabled:!histFlickMask._sw;layer.effect:histFlickMask._sw ? null : hcThumbMaskEffect
                                        Component{id:hcThumbMaskEffect;MultiEffect{maskEnabled:true;maskSource:hcThumbMask;maskThresholdMin:0.5;maskSpreadAtMin:1.0}}
                                        Rectangle{id:hcThumbMask;anchors.fill:parent;radius:6;color:"white";opacity:0;layer.enabled:!histFlickMask._sw}}
                                    Text{visible:(notif.body||"")!=="";Layout.fillWidth:true;text:notif.body||"";color:Theme.cOnSurfVar;font.pixelSize:10;wrapMode:Text.WordWrap;leftPadding:14}
                                    Flow{visible:(notif.actions||[]).length>0 && histCard._choice===null;Layout.fillWidth:true;spacing:5;leftPadding:14
                                        Repeater{model:notif.actions||[];delegate:Rectangle{required property var modelData;visible:modelData.key!=="default";height:22;implicitWidth:haL.implicitWidth+12;radius:6
                                            color:haH.containsMouse?Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.22):Qt.rgba(Theme.cSurfHi.r,Theme.cSurfHi.g,Theme.cSurfHi.b,0.7)
                                            border.width:1;border.color:Qt.rgba(Theme.cPrimary.r,Theme.cPrimary.g,Theme.cPrimary.b,0.3);Behavior on color{ColorAnimation{duration:80}}
                                            Text{id:haL;anchors.centerIn:parent;text:modelData.label||modelData.key||"";color:Config.wsPersistentColor;font.pixelSize:9}
                                            MouseArea{id:haH;anchors.fill:parent;hoverEnabled:true;cursorShape:Qt.PointingHandCursor;onClicked:NotificationsState.invokeAction(notif,modelData.key)}}}}
                                }
                            }
                            MouseArea{id:hcMA;anchors.fill:parent;hoverEnabled:true;z:-1;propagateComposedEvents:true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (notif.isPrompt && !notif.promptResolved) return
                                    if (notif.urgency < 2)
                                        NotificationsState.redirectNotification(notif)
                                    // Close the panel on the next frame so redirectNotification's
                                    // Qt.callLater / Process assignments complete first, preventing
                                    // the panel teardown from racing with Nautilus launch.
                                    Qt.callLater(function() { NotificationsState.historyVisible = false })
                                }
                            }
                        }
                    }
                }
            }
        }
    }



}
