// PeelFollow.qml — where the windows are, as they move: what is stuck on one has
// to go with it.
//
// Hyprland does not say when a window is dragged, so it has to be asked; and by
// the time the answer is on the screen it is two frames old. While somebody
// drags one, its position is carried on to where it will be by then. When it is
// the compositor that sends it somewhere else (another tile), nobody says where
// it is on the way: what is on it waits for it at the other end.
import Quickshell.Hyprland
import QtQuick

Item {
    id: f
    property bool needed: false
    property bool alert: true                // any window may matter. If not, only the ones that carry something…
    property var carriers: []                // …which are these (their addresses); and those only move by hand with the focus on them
    readonly property string active: "0x" + String(Hyprland.activeToplevel?.address ?? "").replace("0x", "")
    readonly property bool restful: !alert && !carriers.includes(active)

    property var wins: []                    // from the one at the bottom to the one on top: { addr, x, y, w, h, ws, cls, unseen: nothing of it is on the screen }
    property bool told: false                // and that is all of them
    property var shown: []                   // the workspaces of this screen that are to be seen, from the one on top: a special one goes over the other
    property var seen: ({})                  // addr → { x, y: where to draw it, gx, gy: where it said it was, how: "drag", "sent" or "" }
    signal moved()
    signal listed()
    signal dragged(string addr)              // somebody has got hold of that one

    function covers(c, x, y) { return x >= c.x && y >= c.y && x < c.x + c.w && y < c.y + c.h }
    // The one on top there.
    function at(x, y) {
        for (const ws of shown)
            for (let i = wins.length - 1; i >= 0; i--) if (wins[i].ws === ws && !wins[i].unseen && covers(wins[i], x, y)) return wins[i]
        return null
    }
    // Can that point of the i-th one be seen?
    function clear(i, x, y) {
        const c = wins[i], level = shown.indexOf(c.ws)
        return level >= 0 && !c.unseen && !wins.some((o, j) => {
            const l = shown.indexOf(o.ws)
            return l >= 0 && (l < level || l === level && j > i) && !o.unseen && covers(o, x, y)
        })
    }

    // ─── when to ask ───
    property real restless: 0                // until then, at every frame
    function stir(ms) {
        restless = Math.max(restless, Date.now() + (ms || 600))
        if (needed && !frames.running) frames.start()
    }
    onNeededChanged: { if (needed) { Hyprland.refreshMonitors(); stir(200) } else { told = false; frames.stop() } }
    Connections {
        target: Hyprland; enabled: f.needed
        function onRawEvent(e) {             // most of what it says moves nothing: a title that changes, five times a second
            if (/^activespecial/.test(e.name)) Hyprland.refreshMonitors()      // Quickshell does not listen to this one
            if (/^activewindow/.test(e.name)) Hyprland.refreshToplevels()      // only who is on top
            else if (/^(open|close|move)|float|full|group|workspace|special|focusedmon|monitor|pin|minimi/.test(e.name)) f.stir()
        }
    }
    Timer {                                  // nobody says when a drag starts
        interval: f.restful ? 1000 : 50
        running: f.needed && !frames.running
        repeat: true; triggeredOnStart: true
        onTriggered: Hyprland.refreshToplevels()
    }
    FrameAnimation {
        id: frames
        onTriggered: {
            f.step(Math.min(frameTime, 0.034))
            Hyprland.refreshToplevels()
            if (Date.now() > f.restless) stop()
        }
    }

    // ─── what they answer ───
    Instantiator {
        model: f.needed ? Hyprland.toplevels : null
        Connections {
            required property var modelData
            target: modelData
            function onLastIpcObjectChanged() { f.heard(modelData.lastIpcObject); f.soon() }      // only if something of it has changed
            Component.onCompleted: { f.heard(modelData.lastIpcObject); f.soon() }
        }
        onObjectRemoved: f.soon()
    }
    property bool listing: false
    function soon() { if (!listing) { listing = true; Qt.callLater(f.list) } }        // the list, once all of them have spoken
    function list() {
        listing = false
        const all = [...Hyprland.toplevels.values].map(t => t.lastIpcObject).filter(c => c && c.at && c.mapped && !c.hidden)
        const ws = c => c.workspace.id ?? c.workspace.name                     // the special ones have no number
        const full = all.filter(c => c.fullscreen).map(ws)                     // a full screen hides the others, but for the ones that are allowed over it
        wins = all.sort((a, b) => (a.floating - b.floating) || (b.focusHistoryID - a.focusHistoryID))
            .map(c => ({ addr: c.address, x: c.at[0], y: c.at[1], w: c.size[0], h: c.size[1], ws: ws(c), cls: c.class,
                         unseen: isPeeled(c) || full.includes(ws(c)) && !c.fullscreen && !c.pinned && !c.allowedOverFullscreen }))
        told = needed
        listed()
    }
    function isPeeled(c) { return (c.tags || []).some(t => t.replace("*", "") === "peeled") }      // it is a sticker now, see ghost() in Peel.qml
    function heard(c) {
        if (!c || !c.at) return
        const s = seen[c.address], X = c.at[0], Y = c.at[1]
        if (!s) {
            seen[c.address] = { x: X, y: Y, gx: X, gy: Y, how: "", fx: 0, fy: 0, vx: 0, vy: 0, ax: 0, ay: 0, rest: 0 }
            return
        }
        const dx = X - s.gx, dy = Y - s.gy
        if (!dx && !dy) return
        s.gx = X; s.gy = Y; s.rest = 0
        if (s.how === "drag") { stir(); return }
        if (s.how === "sent" || Math.abs(dx) + Math.abs(dy) > 110) {          // no hand is that fast: it was sent
            s.how = "sent"; s.rest = -26
            stir(900)
            return
        }
        s.how = "drag"
        s.fx = X; s.fy = Y; s.vx = dx / 3; s.vy = dy / 3; s.ax = dx / 9; s.ay = dy / 9
        stir()
        dragged(c.address)
    }

    // ─── where a dragged one is ───
    // Its position, its speed and how hard it is pushed: each of them corrected a little at
    // every frame with what has been heard since the last one (an alpha-beta-gamma filter;
    // the 0.45 is the one that got closest on recordings of real drags), and then carried
    // `ahead` frames on, which is what the answer takes to reach the screen.
    readonly property real ahead: 2.7
    readonly property real kx: 1 - Math.pow(0.45, 3)
    readonly property real kv: 1.5 * 0.55 * 0.55 * 1.45
    readonly property real ka: Math.pow(0.55, 3)
    function step(dt) {
        const n = Math.max(0.5, Math.min(4, dt * 60)), d = ahead
        for (const a in seen) {
            const s = seen[a]
            if (s.how === "drag") {
                s.vx += s.ax * n; s.vy += s.ay * n
                s.fx += (s.vx - s.ax * n / 2) * n; s.fy += (s.vy - s.ay * n / 2) * n
                const ex = s.gx - s.fx, ey = s.gy - s.fy
                s.fx += kx * ex; s.fy += kx * ey
                s.vx += kv * ex / n; s.vy += kv * ey / n
                s.ax += ka * ex / (n * n); s.ay += ka * ey / (n * n)
                s.x = s.fx + s.vx * d + s.ax * d * d / 2; s.y = s.fy + s.vy * d + s.ay * d * d / 2
                if (++s.rest > 14) { s.how = ""; s.x = s.gx; s.y = s.gy }
                continue
            }
            if (s.how === "sent" && ++s.rest >= 0) s.how = ""
            s.x = s.gx; s.y = s.gy
        }
        moved()
    }
}
