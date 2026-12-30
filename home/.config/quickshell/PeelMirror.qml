// PeelMirror.qml — what a window shows, now: the sticker of a window goes on
// living. `addr`: that very window. `was` and `cls`: it was that one, when it was
// put in the album; when it is not there any more, the only one of its class. If
// there are more, nobody knows which: then it is the picture that was kept.
import Quickshell.Hyprland
import Quickshell.Wayland
import QtQuick

Item {
    id: mirror
    property string addr: ""
    property string was: ""
    property string cls: ""
    property real density: 1             // px of the screen per px of the window
    readonly property bool has: view.hasContent
    readonly property var source: {
        const all = [...Hyprland.toplevels.values], is = a => t => String(t.address).replace("0x", "") === a.replace("0x", "")
        if (addr) return all.find(is(addr))?.wayland ?? null
        const kin = cls ? all.filter(t => t.wayland && t.wayland.appId === cls) : []
        return (kin.find(is(was)) ?? (kin.length === 1 ? kin[0] : null))?.wayland ?? null
    }
    ScreencopyView {
        id: view
        anchors { fill: parent; margins: 36 / mirror.density }
        captureSource: mirror.source
        live: true
        constraintSize: Qt.size(width * mirror.density, height * mirror.density)
    }
}
