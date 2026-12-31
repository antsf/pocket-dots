// PeelDesk.qml — what is behind the windows: the stickers that are on the
// wallpaper and, when the whole screen is pulled off like a tablecloth, the
// wallpaper that was underneath.
import Quickshell
import Quickshell.Wayland
import QtQuick
import "PeelCards.js" as Cards

PanelWindow {
    id: desk
    required property var peel               // the PeelWindow of the same screen
    screen: peel.screen
    visible: items.count > 0 || paperA.opacity > 0 || paperB.opacity > 0 || area.pressed       // (see PeelWindow)
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    anchors { top: true; bottom: true; left: true; right: true }
    WlrLayershell.namespace: "quickshell:peel-desk"
    WlrLayershell.layer: WlrLayer.Bottom
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    mask: Region { regions: desk.regions }
    property list<Region> regions: []
    function remask() {
        const r = []
        for (let i = 0; i < rep.count; i++) { const it = rep.itemAt(i); if (it) r.push(it.region) }
        regions = r
    }

    // ───────────────────────── the wallpaper underneath ─────────────────────────
    // It is here from the moment it is ready, under the frozen screen, so that there is
    // something to see since the first crack. If nobody pulls, nobody knows. If it is
    // pulled, it stays until awww has the same one, and then the two are crossed. That
    // takes a few seconds, and by then it may have been pulled again: so there are two.
    property Paper hung: null                // the one that has been pulled into sight
    property Paper next: paperA              // the one for the next time. Not worked out from the other: awww may be done with that one at any moment
    readonly property string hanging: hung ? hung.path : ""
    property bool parting: false
    function prepare(path) { next.path = path }
    function pull() {                        // the sheet is off: this is the wallpaper now
        if (next.status !== Image.Ready) return ""
        hung = next
        next = hung === paperA ? paperB : paperA
        return hung.path
    }
    function settled() { parting = true; hung = null; parting = false }        // awww has it
    component Paper: Image {
        property string path: ""
        readonly property bool wanted: status === Image.Ready && (desk.hung === this || desk.next === this && desk.peel.frozen)
        anchors.fill: parent
        z: desk.hung === this ? 0 : 1
        source: path ? PeelState.url(path) : ""
        // the size of the screen, and not of this window: it is not up until there is something to show
        sourceSize: Qt.size(desk.peel.modelData.width * desk.peel.scale, desk.peel.modelData.height * desk.peel.scale)
        fillMode: Image.PreserveAspectCrop
        asynchronous: true; cache: false; smooth: true
        opacity: wanted ? 1 : 0
        Behavior on opacity { enabled: desk.parting; NumberAnimation { duration: Appearance.mQuick } }
        onOpacityChanged: if (opacity === 0 && desk.hung !== this && desk.next !== this) path = ""       // eight megabytes
    }
    Paper { id: paperA }
    Paper { id: paperB }

    // ───────────────────────── the stickers ─────────────────────────
    // { key, card, x, y, turn, size }: where its middle is.
    ListModel { id: items; dynamicRoles: true }
    readonly property int count: items.count
    onCountChanged: peel.noteSoon()
    function put(d) { items.append({ d: d }); return d.key }
    function drop(key) { for (let i = 0; i < items.count; i++) if (items.get(i).d.key === key) { items.remove(i); return } }
    function lift(key) { const it = itemOf(key); if (it) { it.out = true; Qt.callLater(() => drop(key)) } }
    function clear() { items.clear() }
    function itemOf(key) {
        for (let i = 0; i < rep.count; i++) { const it = rep.itemAt(i); if (it && it.d.key === key) return it }
        return null
    }
    function all() {
        const r = []
        for (let i = 0; i < rep.count; i++) { const it = rep.itemAt(i); if (it && !it.out) r.push(it) }
        return r
    }
    function at(x, y) {
        for (let i = rep.count - 1; i >= 0; i--) {
            const it = rep.itemAt(i)
            if (!it || it.out) continue
            const c = Math.cos(-it.d.turn) / it.d.size, s = Math.sin(-it.d.turn) / it.d.size, dx = x - it.d.x, dy = y - it.d.y
            if (it.solid(dx * c - dy * s, dx * s + dy * c)) return it
        }
        return null
    }
    Repeater {
        id: rep
        model: items
        PeelPrint {
            id: one
            required property var d
            property bool out: false         // in the hand: here there is nothing left of it
            card: d.card; size: d.size
            x: d.x; y: d.y; rotation: d.turn * 180 / Math.PI
            visible: !out
            readonly property var room: Cards.box(d.card.parts)
            readonly property Region region: Region { item: spot }
            Item {                           // straight on the screen, and round all of it (see slab() in PeelSticker)
                id: spot
                readonly property real c: Math.abs(Math.cos(one.d.turn)); readonly property real s: Math.abs(Math.sin(one.d.turn))
                width: one.room.w * c + one.room.h * s; height: one.room.w * s + one.room.h * c
                x: one.room.x + (one.room.w - width) / 2; y: one.room.y + (one.room.h - height) / 2
                rotation: -one.rotation
            }
        }
        onItemAdded: desk.remask()
        onItemRemoved: desk.remask()
    }

    MouseArea {                              // it is taken here, and the hand that has it goes on in the window on top
        id: area
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: desk.peel.held ? Qt.ClosedHandCursor : Qt.OpenHandCursor
        onPositionChanged: m => desk.peel.hand.move(m.x, m.y)
        onPressed: m => desk.peel.hand.press(m.x, m.y)
        onReleased: desk.peel.hand.release()
        onWheel: w => desk.peel.hand.wheel(w.angleDelta.y > 0)
    }
}
