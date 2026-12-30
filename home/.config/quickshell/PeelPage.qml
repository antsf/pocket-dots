// PeelPage.qml — pull at the bare wallpaper and the whole frozen screen comes
// off, like a tablecloth: what is stuck on it stays where it is, and there is
// another wallpaper underneath. Let go too soon and it goes back.
import QtQuick

Item {
    id: page
    required property var peel
    required property Item frozen            // the frozen screen, with its edges and its holes
    property bool active: false
    property bool flying: false              // it has been pulled far enough: there is no way back
    property bool back: false
    signal gone()

    property vector2d dir: Qt.vector2d(1, 0) // from the hand to the side that comes up first
    property real fold: 0                    // where it folds over, px from the middle along dir
    property real roll: 60
    property real speed: 0
    property real gx: 0; property real gy: 0 // the point of the sheet that is under the finger
    property real age: 0
    readonly property real extent: (Math.abs(dir.x) * width + Math.abs(dir.y) * height) / 2
    readonly property real lead: 2 * fold - extent + Math.PI * roll

    function along(x, y) { return (x - width / 2) * dir.x + (y - height / 2) * dir.y }
    function begin(x, y, tx, ty) {
        const dx = x - tx, dy = y - ty, n = Math.max(1, Math.sqrt(dx * dx + dy * dy))
        dir = Qt.vector2d(dx / n, dy / n); gx = x; gy = y
        fold = extent; roll = 46; speed = 0; age = 0
        flying = back = false
        still.scheduleUpdate()
        active = true
    }
    function end(vx, vy) {
        const far = along(gx, gy) - along(peel.mx, peel.my), v = -(vx * dir.x + vy * dir.y)
        flying = far > extent * 0.45 || v > 900
        back = !flying
    }

    FrameAnimation {
        running: page.active
        onTriggered: {
            const dt = Math.min(frameTime, 0.034), was = page.fold
            if (page.flying) {
                page.speed = Math.max(page.speed, 2600) + 15000 * dt
                page.fold -= page.speed * dt
            } else page.follow(dt, was)
            page.roll += (Math.min(120, 46 + (page.extent - page.fold) * 0.16) - page.roll) * Math.min(1, dt * 12)
            page.peel.swept(page.dir, was, page.fold)
            if (page.fold < -page.extent - page.roll * 1.3) { page.active = false; page.gone() }
            else if (page.back && page.fold > page.extent - 1) page.back = page.active = false
        }
    }
    // The bit of paper under the finger stays under the finger: the fold is always half
    // way between where it was and where it is, and it turns with the hand. (What is up is
    // drawn bigger, see peel-page.vert: that is undone first.)
    function follow(dt, was) {
        const z = 2 * roll, f = 1 + z * 0.00055
        const hx = width / 2 + (peel.mx - width / 2) / f, hy = height / 2 + (peel.my + z * 0.10 - height / 2) / f
        const dx = gx - hx, dy = gy - hy, n = Math.sqrt(dx * dx + dy * dy)
        if (!back && n > 30) {
            const k = Math.min(1, dt * (6 + n * 0.08))
            const ax = dir.x + (dx / n - dir.x) * k, ay = dir.y + (dy / n - dir.y) * k, m = Math.sqrt(ax * ax + ay * ay)
            dir = Qt.vector2d(ax / m, ay / m)
        }
        const goal = back ? extent + 4 : Math.min(extent, (along(hx, hy) + along(gx, gy) - Math.PI * roll) / 2)
        // It does not appear already folded: the edge comes up, and catches up with the hand.
        age += dt
        fold += (goal - fold) * Math.min(1, dt * (back ? 14 : 7 + 48 * Math.min(1, age / 0.20) ** 2))
        speed = Math.max(0, (was - fold) / dt)
    }

    ShaderEffectSource {
        id: still
        visible: false
        width: page.width; height: page.height
        sourceItem: page.frozen; live: false; hideSource: page.active
    }
    component Sheet: ShaderEffect {
        anchors.fill: parent
        property var pic: still
        property real side: 0                // -1 its shadow, 0 the front, 1 the back
        property real fold: page.fold
        property real roll: page.roll
        property real lead: page.lead
        property size size: Qt.size(page.width, page.height)
        property vector2d dir: page.dir
        property color paper: PeelState.paper
        cullMode: ShaderEffect.NoCulling
        vertexShader: PeelState.shader("page.vert")
        fragmentShader: PeelState.shader("page.frag")
    }
    Item {
        anchors.fill: parent
        visible: page.active
        Sheet { side: -1 }
        Sheet { side: 0; mesh: GridMesh { resolution: Qt.size(320, 180) } }
        Sheet { side: 1; mesh: GridMesh { resolution: Qt.size(320, 180) } }
    }
}
