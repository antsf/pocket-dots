// PeelWindow.qml — one per screen: the frozen picture, the things on it, and the
// stickers that stay once it has gone.
//
// It covers the whole screen, but it only takes the pointer where there is a
// sticker, or everywhere while the screen is frozen or the hand is full. The
// ones on the wallpaper are not here: they go behind the windows, in PeelDesk.
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io
import QtQuick
import "PeelCards.js" as Cards

PanelWindow {
    id: win
    required property var modelData
    required property var ctl                // Peel.qml
    screen: modelData

    readonly property bool mine: ctl.output === modelData.name
    readonly property bool session: mine && ctl.mode !== "off"
    readonly property bool frozen: mine && ctl.mode === "on"
    readonly property bool picking: mine && (ctl.mode === "on" || ctl.mode === "leaving")
    // By name, not with monitorFor(): see the note on hlMon in TopShell. And with what hyprctl said at
    // first, because until the first event arrives nobody knows which workspace is on it.
    readonly property var hlMon: [...Hyprland.monitors.values].find(m => m.name === modelData.name) ?? null
    readonly property int desktop: hlMon?.activeWorkspace?.id ?? hlMon?.lastIpcObject?.activeWorkspace?.id ?? 0
    readonly property string special: hlMon?.lastIpcObject?.specialWorkspace?.name ?? ""       // and the one that is over it, if there is one
    readonly property real scale: hlMon && hlMon.scale > 0 ? hlMon.scale : modelData.devicePixelRatio

    visible: picking || session || stickers.count > 0 || desk.count > 0 || album.busy || album.near > 0 || ctl.carrying
             || area.pressed                 // a window that goes with the button down never hears that it was let go
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    anchors { top: true; bottom: true; left: true; right: true }
    WlrLayershell.namespace: "quickshell:peel"
    // Over everything while the screen is frozen, and over the notch while there are pages on it.
    // The rest of the time with the bar: under whatever is full screen.
    WlrLayershell.layer: picking || album.busy ? WlrLayer.Overlay : WlrLayer.Top
    WlrLayershell.keyboardFocus: ctl.testing ? WlrKeyboardFocus.None
        : frozen ? WlrKeyboardFocus.Exclusive
        : album.open && album.keyed ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None

    mask: frozen || held || ctl.carrying ? everything : onlyStickers
    Region { id: everything; width: win.width; height: win.height }
    Region { id: onlyStickers }
    Region {
        id: albumRegion
        x: Math.floor(album.shape.x); y: 0
        width: Math.ceil(album.shape.width); height: Math.ceil(album.shape.y + album.shape.height)
    }
    function remask() {
        const r = album.open ? [albumRegion] : []            // closed, the notch is the notch: its clicks are its own
        for (let i = 0; i < pack.count; i++) { const it = pack.itemAt(i); if (it && !it.root.away) { it.slab(); r.push(it.region) } }
        onlyStickers.regions = r
    }
    Timer { id: later; interval: 60; onTriggered: win.remask() }
    function remaskSoon() { if (!later.running) later.start() }

    // ───────────────────────── what the pieces read ─────────────────────────
    property real mx: -999; property real my: -999           // where the hand is…
    property real hvx: 0; property real hvy: 0               // …how fast it goes, px/s…
    property real ht: 0                                      // …and since when that is known
    property int hot: -1                                     // the thing under it
    property var held: null                                  // the sticker in it
    readonly property bool busy: !!held || page.active
    onBusyChanged: ctl.tell([busy ? "hold" : "free"])        // the eye rests: the machine is for what moves
    property var taken: ({})                                 // things that are not on the frozen screen any more…
    property var takers: ({})                                // …and which sticker each one became
    property var hidden: ({})                                // what went away with something bigger
    property var cuts: ({})                                  // the ones that are ready
    property real wave: 0                                    // the one that freezes the screen: 0 … 1…
    property real waved: 0                                   // …and when it was over
    property real ring: 1                                    // the light on its crest: not again for the screen that comes right after another
    property real offAt: 0
    property real leave: 0                                   // the light coming back: 0 … 1
    property real exitX: 0; property real exitY: 0           // and where from
    readonly property real fromX: ctl.fromX
    readonly property real fromY: ctl.fromY
    readonly property real reach: Math.sqrt(width * width + height * height) + 160
    readonly property var shotItem: under.status === Image.Ready ? under : shot
    readonly property alias follow: follow
    readonly property alias album: album
    readonly property alias desk: desk
    readonly property alias count: stickers.count

    ListModel { id: things; dynamicRoles: true }
    ListModel { id: stickers; dynamicRoles: true }

    // ───────────────────────── one session ─────────────────────────
    Connections {
        target: win.ctl
        enabled: win.mine
        function onBegin() {
            things.clear()
            win.taken = {}; win.takers = {}; win.hidden = {}; win.cuts = {}
            win.hot = -1
            win.asked = win.again = win.nearing = false
            win.sure = win.early = win.waiting = win.bare = null
            win.wave = 0; win.leave = 0
            win.ring = Date.now() - win.offAt < 2500 ? 0 : 1
            win.mx = win.fromX; win.my = win.fromY
            desk.prepare("")
            under.source = ""; shot.source = ""
            shot.source = PeelState.url(win.ctl.shotPath)
            win.surface()
        }
        function onPlate(path) { under.source = PeelState.url(path) }
        function onPapered(path) { desk.prepare(path) }
        function onThing(d) { things.append({ d: d }) }
        function onHide(ids) { const h = Object.assign({}, win.hidden); ids.forEach(i => { h[i] = true }); win.hidden = h }
        function onHotIs(id, yet) { win.answered(id, yet) }
        function onCut(d) { win.onCut(d) }
        function onModeChanged() {
            if (win.ctl.mode === "leaving") {
                win.hot = -1; win.exitX = win.mx; win.exitY = win.my; bye.restart()
                win.bare = null
                if (!page.flying) page.back = page.active                     // it was being pulled off: it goes back
            } else if (win.ctl.mode === "off") {
                win.offAt = Date.now()
                page.active = page.flying = page.back = false
                shot.source = under.source = ""
                things.clear(); win.cuts = {}
                desk.prepare("")
                sinking.restart()
            }
        }
    }
    Connections {                            // the album and what is stuck about are there all day, on every screen
        target: win.ctl
        function onTouch(n, on) {
            const t = win.touching[n], a = t && win.byKey(t[0]), b = t && on >= 0 && win.byKey(t[1][on])
            delete win.touching[n]
            if (a && b && a.phase === "stuck" && !a.on && b.phase === "stuck") a.attach(b)
            else if (a && !b) win.belong(a)
        }
        function onSaved(d) { win.saved(d) }
        function onUnsaved(id) { win.unsaved(id) }
        function onForgot(id) { album.cards = album.cards.filter(c => c.id !== id) }
        function onPinned(stem, to) {
            if (win.pins[stem] !== "") return
            if (to) { win.pins[stem] = to; win.noteSoon() } else delete win.pins[stem]      // it could not be: it is asked again the next time
        }
        function onHung(output) { if (output === win.modelData.name) desk.settled() }
    }
    NumberAnimation { id: bye; target: win; property: "leave"; from: 0.001; to: 1; duration: PeelState.msLeave; easing.type: Easing.InOutSine }
    NumberAnimation { id: sweep; target: win; property: "wave"; from: 0; to: 1; duration: PeelState.msWave; easing.type: Easing.OutSine; onFinished: win.waved = Date.now() }
    Timer { interval: 90000; running: win.frozen; id: bored; onTriggered: win.ctl.stop() }       // nobody there

    // ───────────────────────── the hand ─────────────────────────
    // What the pointer says comes in through here: from this window, or from the desk, that has
    // the ones on the wallpaper. While the button is down the compositor goes on telling the
    // window it went down on, also when the hand is over another screen: what it holds is then
    // unpacked on that one, and from here it is only told how it goes.
    readonly property QtObject hand: QtObject {
        property var at: win
        function move(x, y) {
            const X = x + win.screen.x, Y = y + win.screen.y
            const from = win.ctl.carrier ?? at               // who has it: a click may have taken it on another screen
            const to = from.held && from.held.phase === "held" ? win.ctl.windowAt(X, Y) ?? from : from
            if (to !== from) from.pass(to, X - to.screen.x, Y - to.screen.y)
            at = to
            to.moveTo(X - to.screen.x, Y - to.screen.y)
        }
        function press(x, y) {
            at = win.ctl.carrier ?? win
            at.press(x + win.screen.x - at.screen.x, y + win.screen.y - at.screen.y)
        }
        function release() { at.release(); at = win }
        function wheel(up) { (win.ctl.carrier ?? at).wheel(up) }
    }
    function has(X, Y) { return X >= screen.x && Y >= screen.y && X < screen.x + modelData.width && Y < screen.y + modelData.height }
    function pass(o, x, y) {
        const s = held, d = lying(s), dx = screen.x - o.screen.x, dy = screen.y - o.screen.y
        o.mx = x; o.my = y; o.hvx = hvx; o.hvy = hvy; o.ht = Date.now()
        o.held = o.unpack(d.card, { x: d.x + dx, y: d.y + dy, turn: d.turn, size: d.size },
                          { x: x, y: y, out: s.zoom, passed: true, page: s.modelData.page })
        o.carrying = carrying
        held = null; carrying = false
        gone.keys = gone.keys.concat([s.key]); gone.restart()
    }
    function send(s, o) {                    // its window has gone to that screen
        const d = lying(s), r = tied(s, d)
        s.anchor = null; s.away = true
        o.tie(d, r)
        gone.keys = gone.keys.concat([s.key]); gone.restart()
    }

    function moveTo(x, y) {
        const now = Date.now(), dt = Math.max(1, now - ht) / 1000, k = Math.min(1, dt / 0.035)
        if (dt > 0.12) hvx = hvy = 0
        else { hvx += ((x - mx) / dt - hvx) * k; hvy += ((y - my) / dt - hvy) * k }
        ht = now; mx = x; my = y
        if (bare && !page.active && Math.abs(x - bare.x) + Math.abs(y - bare.y) > 12) page.begin(bare.x, bare.y, x, y)
        if (frozen) bored.restart()
        feel(); look()
    }

    // ── what is under it: the eye knows ──
    property bool asked: false
    property bool again: false               // it has moved since
    property var sure: null                  // where the last question was asked that was not a glance
    function look() {
        if (!frozen || held || bare) return
        if (!early && (stickerAt(mx, my) || album.covers(mx, my))) { hot = -1; return }          // those go first, and nothing lights up under them
        if (asked) { if (!early) again = true; return }      // (once it is pressed, the only question is what there is right there)
        asked = true
        const p = early || { x: mx, y: my }
        const passing = !early && Date.now() - ht < 60 && hvx * hvx + hvy * hvy > 160000         // going by: a glance at what is known will do
        if (passing) settle.restart()
        sure = passing ? null : p
        ctl.tell(["at", Math.round(p.x * scale), Math.round(p.y * scale), passing])
    }
    Timer { id: settle; interval: 70; onTriggered: win.look() }
    Timer { interval: 1500; running: win.asked; onTriggered: { win.asked = false; win.look() } }                   // an answer that got lost
    function answered(id, yet) {             // yet: it is still looking, there will be another answer
        asked = false
        if (yet) sure = null                 // whoever presses now has to wait for the next one
        hot = frozen && !yet && !stickerAt(mx, my) && !album.covers(mx, my) ? id : -1
        if (again) { again = false; look(); if (asked) return }                    // that was the answer for a place it has already left
        if (!early || yet) return
        const e = early
        early = null
        if (id >= 0) { hot = id; take(e.x, e.y); if (e.gone) letGo(); return }
        const click = carrying
        carrying = false
        if (id !== -1) return
        if (e.gone || click) ctl.stop()      // a click there was a click to leave, not to take the whole sheet
        else bare = { x: e.x, y: e.y }
    }

    // ── press ──
    property bool carrying: false            // a plain click takes it too: it stays in the hand until the next one
    property var bare: null                  // pressed on the wallpaper itself: a click leaves, a pull takes it all
    property var early: null                 // pressed before the eye had an answer
    property var since0: ({ t: 0, x: 0, y: 0 })
    function press(x, y) {
        mx = x; my = y
        if (carrying) { carrying = false; letGo(); return }
        since0 = { t: Date.now(), x: x, y: y }
        const s = stickerAt(x, y), leaf = s && s.aloft ? null : album.cardAt(x, y)
        if (leaf) {
            held = unpack(leaf.card, { x: leaf.x, y: leaf.y, turn: leaf.rotation * Math.PI / 180, size: leaf.s },
                          { x: x, y: y, out: grown(leaf.card), page: leaf.card.id })
            return
        }
        if (album.open && album.covers(x, y)) return
        if (s) { raise(s); held = s; s.grabAt(x, y); return }
        if (!frozen) {
            const d = desk.at(x, y)
            if (d) held = unpack(d.d.card, d.d, { x: x, y: y, out: d.d.size, desk: d.d.key })
            return
        }
        // the notch is under the picture: a click opens the album; hold it, and everything goes in
        if (album.covers(x, y)) { suck.restart(); return }
        if (asked) { early = { x: x, y: y, gone: false }; return }             // what there is right here is about to be known
        if (!sure || Math.abs(x - sure.x) + Math.abs(y - sure.y) > 3) { early = { x: x, y: y, gone: false }; look(); return }      // it had only been glanced at
        if (hot === -1) { bare = { x: x, y: y }; return }    // nothing there but wallpaper. (-2 is a hole: a slip of the hand)
        if (hot >= 0) take(x, y)
    }
    function take(x, y) {
        if (hot < 0 || taken[hot]) return
        const c = cuts[hot]
        if (c) spawn(c, x, y)
        else { waiting = { tid: hot, x: x, y: y }; ctl.tell(["take", hot, stem(hot), poses()]) }
    }
    function other(x, y) {                   // the other button: a page out of the album, or out of here
        const c = album.cardAt(x, y)
        if (c) album.toss(c)
        else if (!album.open || !album.covers(x, y)) ctl.stop()
    }

    // ── and release ──
    function fast() { return Date.now() - ht < 90 ? { x: hvx, y: hvy } : { x: 0, y: 0 } }
    function release() {
        if (bare) {
            bare = null
            const v = fast()
            if (page.active) page.end(v.x, v.y); else ctl.stop()
            return
        }
        if (suck.running) { suck.stop(); album.show(); return }
        if (!held && !waiting && !early) return
        if (Date.now() - since0.t < 260 && Math.abs(mx - since0.x) + Math.abs(my - since0.y) < 8) { carrying = true; return }
        letGo()
    }
    function letGo() {
        if (early) early.gone = true
        if (waiting) waiting.gone = true
        if (!held) return
        const s = held, v = fast()
        held = null
        if (s.phase === "held" && album.open && album.covers(mx, my)) keep(s); else s.drop(v.x, v.y)
        feel(); look()
    }
    function wheel(up) {                     // in the hand, bigger or smaller; on the screen, a bigger or a smaller thing
        if (!held && album.open && album.covers(mx, my)) album.wheel(up)
        else if (held) held.zoomTo = Math.max(0.08, Math.min(3, held.zoomTo * (up ? 1.13 : 1 / 1.13)))
        else if (frozen) ctl.tell(["size", up ? 1 : -1])
    }

    // ───────────────────────── stickers ─────────────────────────
    property int top: 1                      // the rank of the last one that was touched
    property int serial: 0
    function each(f) { for (let i = 0; i < pack.count; i++) { const it = pack.itemAt(i); if (it) f(it) } }
    function some(f) { for (let i = 0; i < pack.count; i++) { const it = pack.itemAt(i); if (it && f(it)) return it } return null }
    function byKey(key) { return some(it => it.key === key) }
    function stickerAt(x, y) {
        let best = null
        each(it => {
            if (["load", "pocket", "filing", "gone"].includes(it.phase) || it.lost || it.root.away || it.root.phase === "filing") return
            if ((!best || it.rank >= best.rank) && it.solid(it.mapFromItem(scene, x, y))) best = it
        })
        return best
    }
    // What is stuck on it, which comes up with it.
    function riders(s) { const r = []; each(it => { if (it !== s && it.rides(s)) r.push(it) }); return r.sort((a, b) => a.rank - b.rank) }
    function raise(s) {
        const r = riders(s)
        s.loaded = r.length > 0
        s.rank = ++top; r.forEach(it => { it.rank = ++top })
        snug = album.fitOf(Cards.box(Cards.of([s].concat(r)).parts))
    }
    property real snug: 1                    // how big the one in the hand will be on its page

    // ── a cut: a quick one to start with, and a finer one as soon as it is ready ──
    property var waiting: null
    property bool nearing: false
    function stem(id) { return PeelState.run + "/st-" + ctl.shotN + "-" + Date.now().toString(36) + "-" + (++serial) + "-" + id }
    Timer { interval: 90; running: win.hot >= 0 && !win.nearing && !win.cuts[win.hot] && !win.held; onTriggered: win.near(win.hot) }
    function near(id) { nearing = true; ctl.tell(["near", id, stem(id), poses()]) }
    Timer { interval: 4000; running: win.nearing; onTriggered: win.nearing = false }                          // an answer that got lost
    function onCut(d) {
        if (!d.ask.includes("/st-" + ctl.shotN + "-")) return                  // of a screen that is not there any more
        if (d.near) { const c = cuts; c[d.id] = d; cuts = c; nearing = false }                  // in this order, or it would ask for it again
        if (waiting && waiting.tid === d.id) {
            const w = waiting
            waiting = null
            spawn(d, w.x, w.y, w.gone)
            if (!d.near) near(d.id)
        } else if (d.near) each(it => {
            if (it.modelData.tid === d.id && it.modelData.gen === ctl.shotN && !it.finer && it.stem !== d.stem) it.finer = d
        })
    }
    function spawn(c, x, y, gone) {
        const k = scale
        stickers.append({ d: {
            key: ++serial, tid: c.id, gen: ctl.shotN, stem: c.stem, k: k,
            x: c.x / k, y: c.y / k, w: c.w / k, h: c.h / k, px: x, py: y,
            addr: c.addr || "", cls: classOf(c.addr), grid: c.grid,
            back: c.film || c.moves ? c.ask.split("/").pop() : "",             // it was moving in a terminal, and will want to go back
            film: c.film || "", first: c.first || 0, cols: c.cols || 1, rows: c.rows || 1, gap: c.gap || 0
        } })
        const it = pack.itemAt(pack.count - 1)
        it.rank = ++top
        snug = album.fitOf(Cards.box(Cards.of([it]).parts))
        if (gone) it.drop(0, 0); else held = it
        if (c.addr) {                        // what is on that window comes with it
            each(o => { if (o !== it && o.ride && o.ride.addr === c.addr) o.attach(it) })
            raise(it)
        }
        hot = -1
    }
    function classOf(addr) {
        const a = (addr || "").replace("0x", "")
        const t = a && [...Hyprland.toplevels.values].find(t => String(t.address).replace("0x", "") === a)
        return t && t.wayland ? t.wayland.appId : ""
    }
    function took(id, stem, st) {            // it is up: from now on there is a hole
        const w = Object.assign({}, takers), t = Object.assign({}, taken), c = {}
        w[id] = st; t[id] = true
        // something cut while it still had this in it would bring it out twice
        for (const k in cuts) if (!(cuts[k].inside || []).includes(id)) c[k] = cuts[k]
        takers = w; taken = t; cuts = c
        ctl.tell(["gone", id, st.modelData.back])
    }
    function outside(s) {                    // has all of it left the screen?
        const m = 30, c = s.mapToItem(scene, s.w / 2, s.h / 2), x = s.w * s.es / 2, y = s.h * s.es / 2
        return c.x + x < m || c.y + y < m || c.x - x > width - m || c.y - y > height - m
    }
    function discard(key) {                  // and what was on it goes with it
        const s = byKey(key)
        if (s) riders(s).reverse().forEach(it => { it.on = null; remove(it.key) })
        remove(key)
    }
    function remove(key) {
        for (let i = 0; i < stickers.count; i++) {
            const d = stickers.get(i).d
            if (d.key !== key) continue
            stickers.remove(i)
            if (d.page) album.take(d.page, false)
            ctl.settle(d.addr, d.back)
            break
        }
        remask()
        noteSoon()
    }
    function broken(d) {                     // its files are not there any more: then neither is it, nor what came out of the card with it
        const keys = []
        each(it => { if (it.key === d.key || d.group && it.modelData.group === d.group) keys.push(it.key) })
        if (held && keys.includes(held.key)) { held = null; carrying = false }
        if (d.desk) desk.lift(d.desk)
        keys.forEach(remove)
    }
    function clear() {
        held = null; carrying = false
        const keys = [], below = desk.all().reduce((r, it) => r.concat(it.d.card.parts), [])
        each(it => keys.push(it.key))
        desk.clear()
        keys.forEach(remove)
        below.forEach(p => ctl.settle(p.addr, p.back))
        swallowing = 0; filing = {}; shelving = {}
        album.guest = null
        album.hide()
    }
    function parts() {                       // of everything there is, here and on the wallpaper
        const r = []
        for (let i = 0; i < stickers.count; i++) r.push(stickers.get(i).d)
        desk.all().forEach(it => it.d.card.parts.forEach(p => r.push(p)))
        return r
    }
    function stems() {                       // the cuts that are in use
        const r = parts().map(p => p.stem)
        each(it => { r.push(it.stem); if (it.finer) r.push(it.finer.stem) })
        for (const k in shelving) shelving[k].card.parts.forEach(p => r.push(p.stem))
        return r
    }

    // ── one on top of another ──
    // As the eye wants them, in px of the screen and of the picture: [STEM, px, py, gx, gy, turn, size].
    function pose(it) { return [it.stem, it.ex * scale, it.ey * scale, it.gx * it.k, it.gy * it.k, it.ea, it.es * scale / it.k] }
    function poses() { const r = []; each(it => { if (it.phase === "stuck" && !it.root.away) r.push(pose(it)) }); return r }
    // Where my own things are: they come out in the screenshot, and the eye takes them off it.
    function footprints() {
        const r = []
        each(it => { if (it.phase !== "load" && it.phase !== "gone" && !it.root.away) r.push(pose(it)) })
        desk.all().forEach(it => it.spread(it.d.x, it.d.y, it.d.turn, scale).forEach(p => r.push(p)))
        if (album.busy) r.push([album.shape.x - 8, 0, album.shape.width + 16, album.shape.y + album.shape.height + 14].map(v => Math.round(v * scale)))
        return r
    }
    // It has landed: if that is on top of another one, it belongs to it from now on.
    property var touching: ({})
    function landed(s) {
        const below = []
        each(it => { if (it !== s && it.phase === "stuck" && it.rank < s.rank && !it.rides(s) && !it.root.away) below.push(it) })
        album.stay(); remaskSoon()
        if (!below.length) { belong(s); return }
        below.sort((a, b) => b.rank - a.rank)
        const n = ctl.ticket()
        touching[n] = [s.key, below.map(it => it.key)]
        ctl.need(["touch", n, [pose(s)].concat(below.map(pose))])
    }
    function swept(dir, from, to) {          // the tablecloth goes from under them: they stay, with a shiver as it passes
        each(it => {
            if (it.phase !== "stuck" || it.on) return
            const s = (it.x + it.w / 2 - width / 2) * dir.x + (it.y + it.h / 2 - height / 2) * dir.y
            if (s <= from && s > to) it.shiver(dir.x < 0 ? -1 : 1)
        })
    }

    // ───────────────────────── out of a card ─────────────────────────
    // Out of the album, off the wallpaper or from another screen: every part of it is a sticker again.
    // at: { x, y, turn, size }, where it lies; o: { x, y } where it is held, how big it gets (`out`), where it
    // comes from (`page`, `desk`), whether it was there already (`still`, `anchor`) or in the hand (`passed`).
    property int groups: 0
    function unpack(card, at, o) {
        const g = ++groups, X = o.x ?? at.x, Y = o.y ?? at.y, dx = X - at.x, dy = Y - at.y
        const c = Math.cos(-at.turn) / at.size, s = Math.sin(-at.turn) / at.size
        let first = null
        card.parts.forEach((p, i) => {
            const base = p.on < 0
            stickers.append({ d: {
                key: ++serial, tid: -1, gen: -1, stem: p.stem, k: p.k || 1, x: X, y: Y, w: p.w, h: p.h, px: X, py: Y,
                addr: p.addr || "", was: p.was || "", cls: p.cls || "", back: p.back || "", grid: p.grid,
                film: p.film || "", first: p.first || 0, cols: p.cols || 1, rows: p.rows || 1, gap: p.gap || 0,
                group: g, part: i, of: card.parts.length, on: p.on, ox: p.ox, oy: p.oy,
                gx: base ? p.w / 2 + dx * c - dy * s : p.gx, gy: base ? p.h / 2 + dx * s + dy * c : p.gy,
                ang: base ? at.turn : p.da, zoom: base ? o.out : p.ds, shrink: base ? at.size / o.out : 1,
                page: base && o.page || "", desk: o.desk || 0, still: !!o.still, passed: !!o.passed, anchor: o.anchor || null
            } })
            const it = pack.itemAt(pack.count - 1)
            it.rank = ++top
            if (base) first = it
        })
        snug = album.fitOf(Cards.box(card.parts))
        assembled(g)
        return first
    }
    function assembled(g) {                  // nothing of it is seen until all of it is there
        const all = []
        if (some(it => {
            if (it.modelData.group !== g) return false
            all.push(it)
            return !it.here() || it.phase !== "load"
        })) return
        if (!all.length || all.length < all[0].modelData.of) return
        all.sort((a, b) => a.modelData.part - b.modelData.part).forEach(it => it.begin(all))
        const d = all[0].modelData
        if (d.page) album.take(d.page, true, true)
        if (d.desk) relay.list = relay.list.concat([{ desk: d.desk, seen: 0 }])
    }
    FrameAnimation {                         // the one on the wallpaper goes when this one has been drawn: they are two windows, and each has its own frames
        id: relay
        property var list: []
        running: list.length > 0
        onTriggered: list = list.filter(p => { if (++p.seen < 4) return true; desk.lift(p.desk); return false })
    }
    // As big as it was, unless that is half the screen.
    function grown(card) {
        const b = Cards.box(card.parts), m = Math.max(b.w, b.h) * card.out
        return m <= height * 0.55 ? card.out : card.out * height * 0.26 / m
    }

    // ───────────────────────── where each one stays ─────────────────────────
    // Not on a frozen screen: it belongs to what is under it. On a window, it goes with it; on the
    // wallpaper, behind them all.
    function belong(s) {
        if (s.modelData.page) album.take(s.modelData.page, false)              // and there is another one on its page
        if (session || s.on || s.phase !== "stuck") return
        const X = s.px + screen.x, Y = s.py + screen.y, w = follow.at(X, Y)
        if (w && !ctl.away().includes(w.addr)) {
            s.anchor = { addr: w.addr, cls: w.cls, dx: X - w.x, dy: Y - w.y, w: w.w, h: w.h }
            return
        }
        if (ofWindow(s)) { noteSoon(); return }                                // it is a window out of its place: it stays where it can be seen
        down.list = down.list.concat([s.key])
        if (!down.running) down.start()
    }
    function ofWindow(s) { return [s].concat(riders(s)).some(it => it.modelData.addr) }         // it is a window, or has one on it
    // When the screen comes back, each one goes with what it was left on, once it is known where the windows are now.
    Timer {
        id: sinking
        interval: 160
        onTriggered: if (!win.session) win.each(it => { if (it.phase === "stuck" && !it.on && !it.anchor) win.belong(it) })
    }
    PeelFollow {
        id: follow
        shown: [win.special, win.desktop].filter(w => w)
        needed: album.open || win.riding > 0 || sinking.running || (!win.session && !!win.held)
        alert: album.open || sinking.running || !!win.held
        carriers: { const r = []; if (win.riding > 0) win.each(it => { if (it.ride) r.push(it.ride.addr) }); return r }
        onDragged: if (!win.held) album.hide()
    }
    property int riding: 0                   // how many are on a window

    PeelDesk { id: desk; peel: win }
    Timer {                                  // when it is quite still, it goes down to the wallpaper
        id: down
        property var list: []
        interval: 760
        onTriggered: { const l = list; list = []; l.forEach(k => win.lay(k)) }
    }
    function lay(key) {
        const s = byKey(key)
        if (!s || s.phase !== "stuck" || s.on || s.anchor || session) return
        if (s.awake) { down.list = down.list.concat([key]); down.start(); return }
        const k = desk.put(Object.assign({ key: ++serial }, lying(s)))
        swap.list = swap.list.concat([{ desk: k, key: key, seen: 0 }])
        swap.restart()
    }
    Timer {                                  // both are there for a moment, one on the other
        id: swap
        property var list: []
        interval: 60; repeat: true
        onTriggered: {
            list = list.filter(p => {
                const it = desk.itemOf(p.desk), s = win.byKey(p.key)
                if (!s || s.phase !== "stuck") { desk.drop(p.desk); return false }                 // taken again meanwhile
                if (!it || !it.ready || ++p.seen < 3) return true
                win.discard(p.key)
                return false
            })
            if (!list.length) stop()
        }
    }
    function lying(s, ones) {                // it, with all it has on (or only these), as it lies: where its middle is
        const c = Math.cos(s.ea) * s.es, n = Math.sin(s.ea) * s.es, dx = s.w / 2 - s.gx, dy = s.h / 2 - s.gy
        return { card: Cards.of([s].concat(ones || riders(s))), x: s.ex + dx * c - dy * n, y: s.ey + dx * n + dy * c, turn: s.ea, size: s.es }
    }
    function tied(s, d) {                    // and what that is on: its anchor, seen from its middle
        const r = s.ride
        return r ? Object.assign({}, r, { dx: r.dx + d.x - s.px, dy: r.dy + d.y - s.py }) : null
    }
    function tie(d, r) {                     // that again, on its window, wherever that is now (until it is known, out of sight)
        unpack(d.card, { x: -4000, y: -4000, turn: d.turn, size: d.size }, { out: d.size, still: true, anchor: r })
    }
    // The screen freezes, and the ones on the wallpaper would be under the picture: they come out in front of it.
    function surface() {
        swap.list.forEach(p => desk.drop(p.desk))            // (the ones that are half way down have not left yet)
        swap.list = []
        desk.all().forEach(it => {
            if (!some(s => s.modelData.desk === it.d.key)) unpack(it.d.card, it.d, { out: it.d.size, desk: it.d.key, still: true })
        })
    }

    // ── and tomorrow they are still there: the ones on the wallpaper where they were, and the
    //    ones on a window on the first one of its kind that opens. A window that is out of its
    //    place is back in it by then; what was stuck on it is left on the wallpaper ──
    FileView {
        id: book
        path: PeelState.state + "/stuck-" + win.modelData.name + ".json"
        blockLoading: true; atomicWrites: true; printErrors: false
    }
    property bool restored: false
    property string noted: ""
    property var pins: ({})                  // a cut that was only in memory → its copy on the disk
    function noteSoon() { if (restored) noting.restart() }
    Timer { id: noting; interval: 900; onTriggered: if (win.session || win.held || win.swallowing || swap.running || down.running) restart(); else win.note() }
    function note() {
        const all = desk.all().map(it => Object.assign({}, it.d))
        const window = it => !!it.modelData.addr
        each(s => {                          // the ones on their own or on a window that is out: with what each has on, up to the next window
            if (s.phase !== "stuck" || window(s) || s.on && !window(s.on)) return
            const mine = [s]
            riders(s).forEach(it => { if (!window(it) && mine.includes(it.on)) mine.push(it) })
            const d = lying(s, mine.slice(1)), r = tied(s, d)
            all.push(r ? Object.assign(d, { on: { cls: r.cls, dx: r.dx, dy: r.dy, w: r.w, h: r.h } }) : d)
        })
        let missing = false
        const kept = p => {
            if (PeelState.lasts(p.stem)) return p.stem
            if (pins[p.stem]) return pins[p.stem]
            missing = true
            if (pins[p.stem] === undefined) { pins[p.stem] = ""; ctl.need(["pin", p.stem, PeelState.state + "/cuts/" + p.stem.split("/").pop()]) }
            return ""
        }
        const text = JSON.stringify(all.map(d => Object.assign(d, { key: undefined, card: {
            out: d.card.out, parts: d.card.parts.map(p => Object.assign({}, p, { stem: kept(p) }))
        } })))
        if (missing || text === noted) return                // (as soon as it has its copy, this is asked again)
        noted = text
        book.setText(text)
    }
    function restore() {
        try {
            JSON.parse(book.text() || "[]").forEach(d => {
                if (d.on) tie(d, Object.assign({ addr: "" }, d.on))
                else desk.put(Object.assign({}, d, { key: ++serial }))
            })
        } catch (e) { console.warn("peel: " + book.path + ": " + e) }
        restored = true
    }
    Component.onCompleted: Qt.callLater(restore)
    Component.onDestruction: each(it => ctl.ghost(it.modelData.addr, false))

    // ───────────────────────── the notch ─────────────────────────
    readonly property real slotX: album.shape.x + album.shape.width / 2
    readonly property real slotY: album.shape.y + album.shape.height
    readonly property real slotW: album.shape.width
    readonly property real slotEdge: album.hidden ? slotY - 14 : slotY         // its double is drawn over them; the real one is not
    // How near it the hand is: 0 … 1. What it holds gets smaller on the way, as if the notch
    // pulled. (One that only goes by is left alone.)
    readonly property real pull: {
        const down = Math.max(0, Math.min(1, (400 - my) / 210))
        const side = Math.max(0, Math.min(1, ((album.open ? album.view / 2 : 260) + 160 - Math.abs(mx - slotX)) / 190))
        return Math.max(0, down * side - 0.3) / 0.7
    }
    property bool overSlot: false            // with something in the hand
    function feel() {
        overSlot = !!held && held.phase === "held"
            && Math.abs(mx - slotX) < (album.open ? album.view / 2 + 40 : 260) && my < (album.open ? 260 : 200)
    }
    onOverSlotChanged: {
        if (overSlot) album.show()
        if (overSlot && !held.paged) album.guest = { id: "guest", box: Cards.box(Cards.of([held].concat(riders(held))).parts) }
        else if (!overSlot && album.guest && album.guest.id === "guest") album.guest = null
    }

    // ── left on it: it lies down on its page and stays there for good. One that had come out of it just goes back ──
    property var filing: ({})                // id → { st, down, old, parts }
    function keep(s) {
        const was = s.modelData.page || "", all = [s].concat(riders(s))
        const back = was && album.places[was] && !all.some(it => it.modelData.group !== s.modelData.group)
        const id = back ? was : Date.now().toString(36)
        if (!back) {
            const card = Cards.of(all)
            album.guest = { id: id, box: Cards.box(card.parts) }
            ctl.need(["save", id, card])
        }
        filing[id] = { st: s, down: false, old: !!back }
        s.file(id)
    }
    function saved(d) {
        const f = filing[d.id]
        delete shelving[d.id]
        album.add(d.cards[0], !!f)
        if (f) { f.parts = d.cards.slice(1); lie(d.id) } else album.deal(d.id, d.cards.slice(1))
    }
    function unsaved(id) {                   // it could not be: out with it again
        if (!id) for (const k in pins) if (pins[k] === "") delete pins[k]
        for (const k in filing) {
            const f = filing[k]
            if (id && k !== id || f.old || f.parts) continue
            delete filing[k]
            if (album.guest && album.guest.id === k) album.guest = null
            f.st.spit(slotY + 24 + (f.st.h / 2 - f.st.air) * f.st.zoom)
        }
        for (const k in shelving) {
            const d = shelving[k]
            if (id && k !== id) continue
            delete shelving[k]
            if (d.ride) tie(d, d.ride); else unpack(d.card, d, { out: d.size, still: true })
            sinking.restart()
        }
    }
    function filedAway(s) {
        for (const id in filing) {
            const f = filing[id]
            if (f.st !== s) continue
            f.down = true
            album.gulp(0.35)
            if (f.old) album.take(id, false, true)
            lie(id)
        }
    }
    function lie(id) {                       // the sticker and its page are now the same thing in the same place
        const f = filing[id]
        if (!f || !f.down) return
        if (!album.ready(id)) { landing.restart(); return }
        delete filing[id]
        album.deal(id, f.parts || []); album.stay()
        const key = f.st.key
        f.st.phase = "gone"; riders(f.st).forEach(it => { it.phase = "gone" })
        gone.keys = gone.keys.concat([key]); gone.restart()
    }
    Timer { id: landing; interval: 16; onTriggered: { for (const id in win.filing) win.lie(id) } }
    Timer { id: gone; property var keys: []; interval: 120; onTriggered: { const k = keys; keys = []; k.forEach(win.discard) } }

    // ── or all of them at once: the small ones first, and the big one is the last gulp. Each one gets its page, unless it is on one as it is ──
    property int swallowing: 0
    property var shelving: ({})              // on their way to a page: how each one lay, in case it cannot be
    Timer { id: suck; interval: 500; onTriggered: if (PeelState.out > 0) win.pocketAll(); else album.show() }              // as long as in TopShell
    readonly property alias sucking: suck.running
    function pocketAll() { album.hide(); surface(); suckUp() }
    Timer { id: rising; interval: 16; onTriggered: win.suckUp() }
    function suckUp() {
        if (relay.running || some(it => it.phase === "load")) { rising.restart(); return }         // the ones on the wallpaper are still coming up
        const all = [], away = [], room = s => s.w * s.h * s.zoom * s.zoom
        each(it => { if (it.phase === "stuck" && !it.on) (it.away ? away : all).push(it) })
        all.concat(away).forEach(shelve)
        away.forEach(it => discard(it.key))                  // on another workspace: nobody would see it
        all.sort((a, b) => room(a) - room(b)).forEach((it, i) => { swallowing++; it.pocket(i * 0.24) })
    }
    function shelve(s) {
        const all = [s].concat(riders(s))
        if (album.cards.some(c => c.parts.length === all.length && c.parts.every((p, i) => p.stem === all[i].stem))) return
        const id = Date.now().toString(36) + "-" + ctl.ticket(), d = lying(s)
        shelving[id] = Object.assign(d, { ride: tied(s, d) })
        ctl.need(["save", id, d.card])
    }
    function swallowed(s) {
        swallowing = Math.max(0, swallowing - 1)
        album.gulp(Math.min(1.7, 0.7 + 1.6 * Math.sqrt(s.w * s.h / (width * height)) * s.zoom))
        discard(s.key)
    }

    // ───────────────────────── what is seen ─────────────────────────
    // Opened from the keyboard, the album closes like the other panels of the notch: Escape, or a click outside.
    // (Armed late, for the reason that is in TopShell.) Opened by a sticker it cannot have this: the grab takes
    // the pointer from whoever has it, and that is the hand the sticker is in.
    HyprlandFocusGrab {
        windows: [win, desk]
        active: album.open && album.keyed && album.armed && !win.session
        onCleared: album.hide()
    }
    Item {
        id: scene
        anchors.fill: parent
        focus: true
        Keys.onEscapePressed: if (album.open) album.hide(); else win.ctl.stop()

        Image {
            id: shot
            visible: false
            asynchronous: false; cache: false; smooth: true
            onStatusChanged: {
                if (win.ctl.mode !== "shot") return
                if (status === Image.Error) win.ctl.fail()
                if (status !== Image.Ready) return
                win.ctl.mode = "on"
                sweep.restart()
                scene.forceActiveFocus()
            }
        }
        // the same picture without the stickers that were on the screen: what there is under them
        Image { id: under; visible: false; asynchronous: true; cache: false; smooth: true }
        Item {
            id: ice
            anchors.fill: parent
            // Drawn again only when something in it changes: most of the time, only what is in the hand moves.
            // (Not while it is being pulled off: with a layer of its own it would not hide, and stay there under the sheet.)
            layer.enabled: win.picking && !page.active
            visible: win.picking
            ShaderEffect {
                anchors.fill: parent
                visible: shot.status === Image.Ready
                property var shot: win.shotItem
                property size size: Qt.size(width, height)
                property point from: Qt.point(win.fromX, win.fromY)
                property point exit: Qt.point(win.exitX, win.exitY)
                property real wave: win.wave
                property real ring: win.ring
                property real leave: win.leave
                fragmentShader: PeelState.shader("veil.frag")
            }
            Item {                           // the big ones go behind the small ones (z < 0), but not behind the picture
                anchors.fill: parent
                Repeater { model: things; PeelThing { required property var d; modelData: d; peel: win } }
            }
        }
        PeelPage {
            id: page
            anchors.fill: parent
            peel: win; frozen: ice
            onGone: {
                win.ctl.hang(desk.pull())
                win.ctl.finish()
            }
        }
        Repeater {
            id: pack
            model: stickers
            PeelSticker {
                required property var d
                modelData: d
                peel: win
            }
            onItemAdded: win.remask()
            onItemRemoved: win.remask()
        }
        PeelAlbum {
            id: album
            z: 100000
            width: win.modelData.width; height: win.modelData.height           // of the screen: the window may not be up yet
            peel: win
            onOpenChanged: { win.remask(); if (open) scene.forceActiveFocus() }
        }
        MouseArea {
            id: area
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            readonly property bool over: win.hot >= 0 || !!album.under
                || (win.frozen ? !album.open && album.covers(win.mx, win.my) : !album.covers(win.mx, win.my))
            property bool open: false        // the hand: not for something it only brushes on its way
            Timer { interval: parent.over ? 90 : 300; running: parent.over !== parent.open; onTriggered: parent.open = parent.over }
            readonly property bool full: !!win.held
            onFullChanged: open = true       // from closed to open: never through the arrow
            cursorShape: win.held ? Qt.ClosedHandCursor : open ? Qt.OpenHandCursor : Qt.ArrowCursor
            onPositionChanged: m => win.hand.move(m.x, m.y)
            onExited: if (!win.frozen && !win.held) win.moveTo(-999, -999)
            onPressed: m => m.button === Qt.RightButton ? win.other(m.x, m.y) : win.hand.press(m.x, m.y)
            onReleased: m => { if (m.button === Qt.LeftButton) win.hand.release() }
            onWheel: w => win.hand.wheel(w.angleDelta.y > 0)
        }
    }
}
