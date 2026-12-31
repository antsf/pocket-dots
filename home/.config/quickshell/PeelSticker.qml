// PeelSticker.qml — a thing off the screen. It peels, hangs from the hand, flies
// and sticks. Stuck on another one, it goes wherever that one goes, and bends
// with it.
//
// Its movement is worked out by hand at every frame (step(), below), like the
// thing it imitates: springs that hold it to the fingers, a weight that swings
// under them, and a sheet that arrives later the further it is from the hand.
import Quickshell
import QtQuick
import "PeelCards.js" as Cards

Item {
    id: st
    required property var peel               // the PeelWindow it is on
    // { key, tid, gen, stem, x, y, w, h, k, px, py, addr, cls, grid, film, … }. When it comes out of a card,
    // also { group, part, of, on, ox, oy, gx, gy, ang, zoom, shrink }: see unpack() in PeelWindow.
    required property var modelData
    readonly property int key: modelData.key
    property string phase: "load"            // load → glued → held → flying → stuck. And, into the notch: filing, pocket → gone
    readonly property bool awake: phase !== "stuck" || lift > 0.004 || Math.abs(ang - restAng) > 0.0005
                                  || Math.abs(zoomTo - zoom) > 0.001 || (!on && shrink < 0.999)

    // ── the sheet, in px of the window. It may be swapped for a finer cut while it is in the hand ──
    property string stem: modelData.stem
    readonly property real k: modelData.k || 1               // px of the picture per px of its own
    property real w: modelData.w; property real h: modelData.h
    readonly property real air: 36 / k                       // that much is left round it
    readonly property real rim: PeelState.rim(w - 2 * air, h - 2 * air)
    readonly property bool kept: !!modelData.group           // it came out of a card: it goes on being the one in there
    readonly property string cls: modelData.cls || ""
    readonly property int frame: reel.frame                  // which of its pictures it shows, if it moves

    // ── where it is: the point it is held by, on the screen and on itself, and how it turns round it ──
    property real px: modelData.px; property real py: modelData.py
    property real gx: kept ? modelData.gx : modelData.px - modelData.x
    property real gy: kept ? modelData.gy : modelData.py - modelData.y
    property real vx: 0; property real vy: 0
    property real ang: modelData.ang ?? 0; property real va: 0
    property real restAng: modelData.ang ?? 0
    property real lift: 0; property real vl: 0               // 0 stuck … 1 off the screen
    property real shrink: modelData.shrink ?? 1              // near the notch
    property real zoom: modelData.zoom ?? 1                  // the wheel
    property real zoomTo: modelData.zoom ?? 1
    property real clock: 0; property real age: 0
    property real pullX: 0; property real pullY: 0           // how hard it is being dragged
    property real border: 0
    property real gloss: 0

    // ── the peel itself ──
    property var foldDir: Qt.vector2d(0.6, 0.8)
    property real curl: 0                                    // 0 flat … 1 rolled all the way
    readonly property real extent: Math.abs(foldDir.x) * (w / 2 - air) + Math.abs(foldDir.y) * (h / 2 - air) + 6
    readonly property real roll: Math.max(9, Math.min(54, Math.min(w, h) * 0.085))
    // What was behind a window or under another sticker stays there until it comes off
    readonly property real tucked: !kept && !again && freed > -extent - 16 ? 1 : 0
    property real freed: 99999                               // how far the fold has been

    // What is in the hand goes over everything, the notch too.
    property int rank: 1
    readonly property bool aloft: root.phase === "held" || root.phase === "filing"
                                  || (root.paged && root.phase !== "stuck" && root.phase !== "pocket")
    z: rank + (aloft ? 150000 : 0)

    // ── stuck on another one: where on it (in its own px), and the turn and the size it had then ──
    property var on: null
    property real ox: 0; property real oy: 0; property real oa: 0; property real oz: 1
    readonly property var root: on ? on.root : st
    // where it is, whoever moves it
    readonly property real ea: on ? on.ea - oa + ang : ang
    readonly property real es: on ? on.es / oz * zoom * shrink : zoom * shrink
    readonly property real ex: on ? on.ex + ((ox - on.gx) * Math.cos(on.ea) - (oy - on.gy) * Math.sin(on.ea)) * on.es : px
    readonly property real ey: on ? on.ey + ((ox - on.gx) * Math.sin(on.ea) + (oy - on.gy) * Math.cos(on.ea)) * on.es : py
    // and how it bends: when the one below is in the hand, exactly like the one below
    readonly property bool towed: !!on && on.blift > 0.002
    readonly property real blift: towed ? on.blift : lift
    readonly property real btime: towed ? on.btime : clock
    readonly property real bref: towed ? on.bref * on.es / es : Math.max(70, Math.sqrt(w * w + h * h) * 0.5)
    readonly property point bgrab: towed ? inMine(on.bgrab.x - ox, on.bgrab.y - oy, on.es / es, gx, gy) : Qt.point(gx, gy)
    readonly property point bpull: towed ? inMine(on.bpull.x, on.bpull.y, 1, 0, 0) : Qt.point(pullX, pullY)
    function inMine(dx, dy, z, x0, y0) {
        const a = on.ea - ea, c = Math.cos(a), s = Math.sin(a)
        return Qt.point(x0 + (dx * c - dy * s) * z, y0 + (dx * s + dy * c) * z)
    }
    function attach(b) {
        const c = Math.cos(-b.ea), s = Math.sin(-b.ea), dx = (px - b.ex) / b.es, dy = (py - b.ey) / b.es
        ox = b.gx + dx * c - dy * s; oy = b.gy + dx * s + dy * c
        oa = b.ea; oz = b.es
        on = b
        away = false                         // from now on that is a matter of what it is on
    }
    function detach() {
        const s = [ex, ey, ea, es]
        on = null
        px = s[0]; py = s[1]; ang = s[2]; zoom = zoomTo = s[3] / shrink
    }
    function rides(b) { return !!on && (on === b || on.rides(b)) }

    x: ex - gx; y: ey - gy
    width: w; height: h
    transform: [
        Rotation { origin.x: st.gx; origin.y: st.gy; angle: st.ea * 180 / Math.PI },
        Scale { origin.x: st.gx; origin.y: st.gy; xScale: st.es; yScale: st.es }
    ]
    // Is there anything of it at that point (in its own px), or only the air round it?
    readonly property var grid: (fine ? finer : modelData).grid
    function solid(p) { return Cards.solid(grid, p.x, p.y, w, h) }
    // Where the compositor lets it have the pointer: the clicks beside it are not its own. A Region takes only two
    // corners of its item, so those have to lie straight on the screen, whatever the turn of this.
    property var slabs: []
    property string slabbed: ""
    function slab() {                        // when it is quite still, and when it is in sight again (see remask() in PeelWindow)
        const now = [w, h, fine, ea.toFixed(3)].join()
        if (now === slabbed) return
        slabbed = now
        slabs = Cards.slabs(grid, w, h, ea, 8)
    }
    onAwakeChanged: if (!awake) peel.remaskSoon()
    Item {
        x: st.w / 2; y: st.h / 2; rotation: -st.ea * 180 / Math.PI
        Repeater {
            id: straight
            model: 16
            Item {
                id: one
                required property int index
                readonly property var at: st.slabs[index] ?? [0, 0, 0, 0]
                readonly property Region region: Region { item: one }
                x: at[0]; y: at[1]; width: at[2]; height: at[3]
            }
        }
    }
    readonly property Region region: Region { regions: [rows, cols] }
    Region { id: rows }
    Region { id: cols; intersection: Intersection.Intersect }
    Component.onCompleted: {
        const r = Array.from({ length: 16 }, (_, i) => straight.itemAt(i).region)
        rows.regions = r.slice(0, 8); cols.regions = r.slice(8)
    }

    // ───────────────────────── its pictures ─────────────────────────
    readonly property Image mapOf: mapImg
    Image {
        id: mapImg
        visible: false; asynchronous: true; mipmap: true; cache: st.kept
        source: PeelState.mapOf(st.stem)
        onStatusChanged: st.arrived()
    }
    Image {
        id: picImg
        visible: false; asynchronous: true; mipmap: true; cache: st.kept
        source: PeelState.picOf(st.stem)
        onStatusChanged: st.arrived()
    }
    function here() { return mapImg.status === Image.Ready && picImg.status === Image.Ready }
    function arrived() {
        if (phase !== "load") return
        if (mapImg.status === Image.Error || picImg.status === Image.Error) {
            const p = peel, d = modelData
            Qt.callLater(() => p.broken(d))  // (a function of its own: of several calls to the same one, only the last is made)
        }
        if (!here()) return
        border = rim
        if (kept) { peel.assembled(modelData.group); return }
        phase = "glued"; age = 0
        if (modelData.gen === peel.ctl.shotN) peel.took(modelData.tid, modelData.stem, st)
        peel.ctl.ghost(modelData.addr, true)
    }
    // Out of a card: nothing of it shows until all of it is there.
    property bool paged: false
    function begin(all) {
        if (phase !== "load") return
        if (modelData.on >= 0) {
            on = all[modelData.on]
            ox = modelData.ox; oy = modelData.oy; oa = 0; oz = 1
            phase = "stuck"
        } else if (modelData.still) {        // it was there already
            phase = "stuck"; anchor = modelData.anchor || null
        } else {
            again = paged = true; loaded = all.length > 1
            age = 0
            if (modelData.passed) { phase = "held"; lift = 1; age = 1 }        // in the hand already, on the screen next to this one
            else phase = "glued"
        }
    }

    // A finer cut has arrived: it is loaded aside, and the two are swapped at once.
    property var finer: null
    property bool fine: false
    Image {
        id: map2
        visible: false; asynchronous: true; mipmap: true; cache: false
        source: st.finer ? PeelState.mapOf(st.finer.stem) : ""
        onStatusChanged: st.swap()
    }
    Image {
        id: pic2
        visible: false; asynchronous: true; mipmap: true; cache: false
        source: st.finer ? PeelState.picOf(st.finer.stem) : ""
        onStatusChanged: st.swap()
    }
    function swap() {
        if (!finer || map2.status !== Image.Ready || pic2.status !== Image.Ready) return
        gx += modelData.x - finer.x / k; gy += modelData.y - finer.y / k
        w = finer.w / k; h = finer.h / k
        fine = true
        stem = finer.stem
    }
    PeelReel {
        id: reel
        of: st.fine ? st.finer : st.modelData
        running: !!order && st.phase !== "load" && st.phase !== "glued" && st.phase !== "gone"
    }
    // A window is not a picture of a window: what it shows goes on moving.
    readonly property real fresh: alive.item && alive.item.has ? 1 : 0         // all at once: two spectrums, one on the other, are none
    Loader {
        id: alive
        active: (!!st.modelData.addr || !!st.cls) && !st.root.away             // it asks for a new picture every time it is drawn, whether it is seen or not
        sourceComponent: PeelMirror {
            width: st.w; height: st.h
            addr: st.modelData.addr || ""; was: st.modelData.was || ""; cls: st.cls; density: st.k
        }
    }
    ShaderEffectSource {
        id: aliveTex
        visible: false
        width: st.w; height: st.h
        sourceItem: alive.item; hideSource: true; live: true; mipmap: true
    }

    component Sheet: PeelSheet {
        width: st.w; height: st.h
        map: st.fine ? map2 : mapImg
        pic: st.fine ? pic2 : picImg
        alive: st.fresh > 0 ? aliveTex : pic
        fresh: st.fresh
        tucked: st.tucked; freed: st.freed
        side: -1
        fold: st.extent - st.curl * st.extent * 2
        roll: st.curl > 0.001 ? st.roll : 0
        lift: st.blift; time: st.btime; ref: st.bref
        range: 28 / st.k
        border: Math.min(14, st.border / Math.max(0.05, st.es))
        gloss: st.gloss
        grab: st.bgrab
        pull: Qt.vector2d(st.bpull.x, st.bpull.y)
        foldDir: st.foldDir
        ceiling: st.root.sliding ? 1 - 2 * st.peel.slotEdge / st.peel.height : 9        // going into the notch, nothing of it comes out above
        cell: reel.cell
        mesh: GridMesh {
            resolution: Qt.size(Math.max(12, Math.min(72, Math.round(st.w / 7))), Math.max(12, Math.min(72, Math.round(st.h / 7))))
        }
    }
    Item {
        visible: st.phase !== "load" && st.phase !== "gone" && opacity > 0
        opacity: st.root.away ? 0 : 1
        Behavior on opacity { NumberAnimation { duration: Appearance.mQuick } }
        Sheet {                              // its shadow. The light comes from the top left, whatever the sheet turns
            readonly property real up: Math.max(0, st.lift)
            readonly property real sx: 1 + 9 * up
            readonly property real sy: 2 + 17 * up
            x: (sx * Math.cos(st.ea) + sy * Math.sin(st.ea)) / st.es
            y: (sy * Math.cos(st.ea) - sx * Math.sin(st.ea)) / st.es
            soft: Math.min(24, (3 + 19 * up) / Math.max(0.05, st.es))
            paper: Qt.rgba(0, 0, 0, (0.42 - 0.10 * up) * Math.min(1, st.border / 3))
        }
        Sheet { side: 0 }
        Sheet {                              // the roll's own shadow, on the part still glued
            visible: st.curl > 0.001
            side: 1; soft: 9; x: -st.foldDir.x * 5; y: 4 - st.foldDir.y * 5
            opacity: Math.min(1, st.curl * 6); paper: Qt.rgba(0, 0, 0, 0.34)
        }
        Sheet { visible: st.curl > 0.001; side: 1 }
    }

    // ───────────────────────── stuck on a window ─────────────────────────
    // { addr, cls, dx, dy, w, h }: which one, where on it from its corner, and how big it was then.
    property var anchor: null
    readonly property var ride: anchor && !on ? anchor : null
    readonly property bool rider: !!ride
    onRiderChanged: { peel.riding += rider ? 1 : -1; peel.noteSoon() }
    onOnChanged: peel.noteSoon()
    Component.onDestruction: if (rider) peel.riding--
    property bool away: false                // its window is somewhere else
    onAwayChanged: peel.remaskSoon()
    Connections {
        target: st.peel.follow; enabled: st.rider
        function onMoved() { st.ridden() }
        function onListed() { st.ridden() }
    }
    function ridden() {
        if (!ride || phase !== "stuck") { away = false; return }
        const f = peel.follow, i = f.wins.findIndex(c => c.addr === ride.addr), c = f.wins[i], w = f.seen[ride.addr]
        if (!c || !w) {                      // closed
            if (peel.ofWindow(st)) { anchor = null; away = false; return }     // …and this is a window as well: it stays where it can be seen
            // when there is another one like that, it is its sticker. One of this screen, if there is
            const kin = f.wins.filter(c => c.cls === ride.cls && !c.unseen), other = kin.find(c => f.shown.includes(c.ws)) ?? kin[0]
            if (other) anchor = Object.assign({}, ride, { addr: other.addr })
            else away = f.told
            return
        }
        if (w.how !== "sent" && !f.shown.includes(c.ws)) {                     // on another workspace. If that is the one of another screen, it goes there
            const o = peel.ctl.windows.find(o => o !== peel && o.follow.shown.includes(c.ws))
            if (o) { peel.send(st, o); return }
        }
        // if it is not that big any more, as far as it was from the side it was nearest to
        const side = (d, was, is) => Math.max(0, Math.min(is, was && d > was / 2 ? d + is - was : d))
        const dx = side(ride.dx, ride.w, c.w), dy = side(ride.dy, ride.h, c.h)
        const x = w.x - peel.screen.x + dx, y = w.y - peel.screen.y + dy
        away = w.how === "sent" || !f.clear(i, w.x + dx, w.y + dy)             // on its way, on another workspace, or behind another one
        if (px !== x || py !== y) { px = x; py = y; peel.remaskSoon() }
    }

    // ───────────────────────── what is done to it ─────────────────────────
    property real restX: modelData.px; property real restY: modelData.py      // where the hand took it
    property bool again: false               // it had been taken before: it comes off more easily
    property bool loaded: false              // it has others on it: it comes up in one piece
    property bool decided: false             // which edge comes up
    property bool letGo: false               // before it had come off
    property real tvx: 0; property real tvy: 0               // how fast the hand went then: a flick faster than the glue…
    property real tx0: 0; property real ty0: 0               // …and where it was
    property bool lost: false                // thrown hard enough to leave the screen: it does not come back

    function grabAt(x, y) {                  // one that was already stuck
        if (on) detach()
        const z = zoom * shrink, c = Math.cos(-ang) / z, s = Math.sin(-ang) / z, dx = x - px, dy = y - py
        gx += dx * c - dy * s; gy += dx * s + dy * c
        anchor = null
        px = x; py = y; vx = vy = 0; restX = x; restY = y
        phase = "glued"; age = 0; curl = 0; gloss = 0
        decided = letGo = false; again = true
    }
    function drop(hx, hy) {
        if (phase === "glued" || phase === "load") {
            letGo = true
            tvx = hx; tvy = hy; tx0 = peel.mx; ty0 = peel.my
            return
        }
        if (hx * hx + hy * hy > 490000) { vx = hx; vy = hy }
        fly()
    }
    function fly(late) {
        if (vx * vx + vy * vy < 490000) { stick(); return }
        const c = mapToItem(peel.contentItem, w / 2, h / 2)
        const x = c.x + (late ? tx0 - px : 0) + vx / 4.2, y = c.y + (late ? ty0 - py : 0) + vy / 4.2
        // a push ends where it ends; but nobody lets go at that speed by accident
        lost = x < 0 || y < 0 || x > peel.width || y > peel.height || vx * vx + vy * vy > 1500 * 1500
        if (lost) {
            const q = (vx * (h / 2 - gy) - vy * (w / 2 - gx)) / (w * w + h * h) * -5
            vx *= 1.7; vy *= 1.25
            va += Math.sign(q || 1) * Math.max(1.7, Math.min(4.5, Math.abs(q)))
        }
        phase = "flying"
    }
    function spit(y) { lost = false; vx = 0; vy = (y - py) * 4.2; phase = "flying" }          // out of the notch again: it flies down to there
    function stick() {
        phase = "stuck"
        vx = vy = 0
        restAng = Math.max(-0.16, Math.min(0.16, ang))
        shine.restart()
        peel.landed(st)
    }
    NumberAnimation { id: shine; target: st; property: "gloss"; from: 0; to: 1; duration: 700; easing.type: Easing.InOutSine }
    property real loose: 0
    function shiver(way) {                   // the tablecloth has gone from under it
        const m = Math.min(1, 260 / Math.sqrt(w * h))
        va += way * 2.2 * m; ang += 0.0012 * way
        vl += 1.2 + 2.2 * m; lift += 0.005
        loose = 1
    }

    // ── into the notch. Onto a page of the album: over it, smaller on the way, and it lies down there ──
    property string page: ""
    property bool filed: false
    property real x0: 0; property real y0: 0; property real a0: 0; property real s0: 1       // where it leaves from
    function file(id) { middle(); page = id; filed = false; phase = "filing" }
    // ── or all at once: it flies under the slot, small and straight, and slides up behind it ──
    property real wait: 0
    property bool sliding: false
    readonly property real fit: Math.min(1, peel.slotW * 0.74 / (w - 2 * air), 92 / (h - 2 * air)) / zoom
    function pocket(delay) { middle(); wait = delay; phase = "pocket" }
    function middle() {                      // from now on it is held by the middle
        if (on) detach()
        const c = Math.cos(ang) * zoom * shrink, s = Math.sin(ang) * zoom * shrink, dx = w / 2 - gx, dy = h / 2 - gy
        px += dx * c - dy * s; py += dx * s + dy * c
        gx = w / 2; gy = h / 2
        x0 = px; y0 = py; a0 = ang; s0 = shrink
        age = 0; vx = vy = va = 0; restAng = 0; anchor = null
        shine.stop(); gloss = 0
    }

    // ───────────────────────── every frame ─────────────────────────
    FrameAnimation {
        running: st.awake && st.phase !== "load" && st.phase !== "gone"
        onTriggered: {
            const n = 4, dt = Math.min(frameTime, 0.034) / n
            for (let i = 0; i < n && st.phase !== "gone"; i++) st.step(dt)
        }
    }
    function ease(a, b, v) { const u = Math.max(0, Math.min(1, (v - a) / (b - a))); return u * u * (3 - 2 * u) }
    function step(dt) {
        age += dt
        if (phase === "glued") stepGlued(dt)
        else if (phase === "pocket") stepPocket(dt)
        else if (phase === "filing") stepFiling(dt)
        else stepFree(dt)
    }

    function stepGlued(dt) {
        const dx = peel.mx - restX, dy = peel.my - restY, d = Math.sqrt(dx * dx + dy * dy)
        if (!decided && (age > 0.16 || d > 3.5)) {           // which edge comes up: the one you are pulling away from
            decided = true
            let ux = gx - w / 2, uy = gy - h / 2
            if (d > 3.5) { ux = -dx; uy = -dy }
            else if (Math.abs(ux) < w * 0.12 && Math.abs(uy) < h * 0.12) { ux = 0.6; uy = 0.8 }
            const n = Math.max(0.001, Math.sqrt(ux * ux + uy * uy))
            foldDir = Qt.vector2d(ux / n, uy / n)
            age = 0.07
        }
        border = rim
        if (decided && d > 24) age += dt * Math.min(4, (d - 24) / 24)        // the harder it is pulled, the sooner it gives: it never stays behind the hand
        // a small one needs longer to be seen coming off, and a very big one takes its time
        const end = loaded && paged ? 0.08 : again || letGo ? 0.20 : w * h > 700000 ? 0.55 : w * h < 90000 ? 0.46 : 0.40
        if (decided && !loaded) curl = Math.max(curl, 0.60 * (again && !paged ? 0.5 : 1) * ease(0.05, end, age))
        if (curl > 0) freed = Math.min(freed, extent - curl * extent * 2)
        const give = Math.min(1, 16 / Math.max(16, d)) * 0.5 // still glued: it gives a little
        px += (restX + dx * give - px) * Math.min(1, dt * 22); py += (restY + dy * give - py) * Math.min(1, dt * 22)
        lift += (0.10 - lift) * Math.min(1, dt * 14)
        if (age <= end) return
        phase = "held"; age = 0; vl = 5
        if (letGo && tvx * tvx + tvy * tvy > 490000) { letGo = false; vx = tvx; vy = tvy; fly(true) }
    }

    function drag(nx, ny, dt) {              // moved by somebody else: it bends all the same
        pullX += ((nx - px) / dt / 1900 - pullX) * 0.2; pullY += ((ny - py) / dt / 1900 - pullY) * 0.2
        px = nx; py = ny
        clock += dt
    }
    function stepPocket(dt) {
        if (age < wait) return
        const a = age - wait, half = (h - 2 * air) * fit * zoom / 2, under = peel.slotY + half + 10
        if (a < 0.26) {
            const u = 1 - Math.pow(1 - a / 0.26, 2)
            drag(x0 + (peel.slotX - x0) * u, y0 + (under - y0) * u + Math.sin(u * Math.PI) * 26, dt)
            ang = a0 * (1 - u); shrink = s0 + (fit - s0) * u
            lift += (1 - lift) * Math.min(1, dt * 18)
            return
        }
        const u = Math.min(1, (a - 0.26) / 0.11)
        sliding = true
        px = peel.slotX; py = under - (under + half + 12) * u * u
        ang = 0; shrink = fit; pullX = 0; pullY = -0.5 * u
        if (u >= 1) { phase = "gone"; const p = peel, me = st; Qt.callLater(() => p.swallowed(me)) }
    }
    function stepFiling(dt) {
        const u = Math.min(1, age / 0.34), e = u * u * (3 - 2 * u), at = peel.album.spot(page)      // its page may move meanwhile
        drag(x0 + (at.x - x0) * e, y0 + (at.y - y0) * e - Math.sin(u * Math.PI) * 20, dt)
        ang = a0 + (at.a - a0) * e; shrink = s0 * Math.pow(at.s / zoom / s0, e)
        lift += ((u < 0.8 ? 0.9 : 0) - lift) * Math.min(1, dt * (u < 0.8 ? 14 : 30))
        if (u >= 1 && !filed) { filed = true; pullX = pullY = 0; shine.restart(); peel.filedAway(st) }
    }

    function stepFree(dt) {                  // held, flying or stuck
        const wasx = vx, wasy = vy
        if (freed > -extent - 16) freed -= extent * 9 * dt   // the rest of it comes out from the fold on
        const near = phase === "held" && !letGo ? 1 - peel.pull * (1 - Math.min(1, peel.snug * 1.12 / zoom)) : 1
        shrink += (near - shrink) * Math.min(1, dt * 11)
        if (phase === "held") {
            const q = 1 + 2 * Math.exp(-age * 9), k = 430 * q, c = 32 * Math.sqrt(q)       // the glue gives all at once: it jumps to the hand
            const tx = letGo ? tx0 : peel.mx, ty = letGo ? ty0 : peel.my      // let go before it had come off: it goes to where that was
            const go = !letGo && Date.now() - peel.ht < 60 ? 0.92 : 0          // it is held, not towed: nearly all of the hand's speed is its own
            vx += (k * (tx - px) - c * (vx - go * peel.hvx)) * dt; vy += (k * (ty - py) - c * (vy - go * peel.hvy)) * dt
            if (letGo && age > 0.08 && Math.abs(tx - px) + Math.abs(ty - py) < 8) { letGo = false; vx = vy = 0; stick() }
        } else if (phase === "flying") {
            const f = Math.exp(-dt * (lost ? 0.5 : 4.2))
            vx *= f; vy *= f
            if (lost) vy += 1500 * dt
            else if (vx * vx + vy * vy < 2500) stick()
            if (peel.outside(st)) { phase = "gone"; const p = peel, k = key; Qt.callLater(() => p.discard(k)); return }
        }
        px += vx * dt; py += vy * dt
        curl += (0 - curl) * Math.min(1, dt * 13)
        if (curl < 0.002) curl = 0
        zoom += (zoomTo - zoom) * Math.min(1, dt * 16)
        // the weight hangs from the fingers: when the hand speeds up or stops, it swings
        const c = Math.cos(ang), s = Math.sin(ang), lx = w / 2 - gx, ly = h / 2 - gy
        const rx = lx * c - ly * s, ry = lx * s + ly * c, r2 = rx * rx + ry * ry + (w * w + h * h) / 10 + 900
        const free = phase !== "stuck", held = phase === "held" || !lost
        const swing = free ? 1.15 * (rx * -(vy - wasy) / dt - ry * -(vx - wasx) / dt) / r2 : 0
        const stiff = free ? (held ? 62 : 0) : 420, damp = free ? (held ? 5.6 : 0.4) : 34 - 26 * loose
        va += (swing - stiff * (ang - restAng) - damp * va) * dt
        loose *= Math.exp(-dt * 2.6)
        if (free) restAng += (0 - restAng) * Math.min(1, dt * 5)
        ang = lost ? ang + va * dt : Math.max(-0.6, Math.min(0.6, ang + va * dt))
        // lift: a spring, so that it lands with a slap
        const up = free ? 1 : 0, kl = up ? 170 : 520, cl = up ? 17 : 25
        vl += (kl * (up - lift) - cl * vl) * dt; lift += vl * dt
        border = rim
        // and what the sheet feels of all that, in its own axes
        const co = Math.cos(-ang), si = Math.sin(-ang), m = Math.min(1, dt * 16)
        pullX += ((vx * co - vy * si) / 1500 - pullX) * m; pullY += ((vx * si + vy * co) / 1500 - pullY) * m
        clock += dt
    }
}
