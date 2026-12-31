// PeelAlbum.qml — the sticker album, which is the notch. What is left on it
// stays for good and can be taken out again, as many times as you like. It also
// swallows, all at once, whatever is stuck about.
//
// The black is not drawn here: it is the notch of TopShell, that opens with its
// own springs because "album" is one more of its panels. This is only what there
// is on it, drawn by the window the stickers are on: from the page to the hand
// and from the hand to the page nothing has to change windows. With the screen
// frozen, though, the real notch is under the picture; then its double is seen,
// that copies it frame by frame.
import Quickshell
import Quickshell.Io
import QtQuick
import "PeelCards.js" as Cards

Item {
    id: al
    required property var peel               // the PeelWindow it is on
    readonly property string screenName: peel.modelData.name
    readonly property bool mine: screenName === ShellState.focusedMon         // the only notch that unfolds
    readonly property bool open: mine && ShellState.mode === "album"
    readonly property bool busy: open || face.visible
    property bool since: false               // it has been open, and the notch is not back to its size yet
    function show() { if (mine && !open) ShellState.panel = "album" }
    function hide() { if (open) ShellState.closePanel() }
    // With a key, and not because something came near: then it closes like the other panels, see PeelWindow.
    property bool keyed: false
    property bool armed: false
    Timer { id: arm; interval: 400; onTriggered: al.armed = true }
    onOpenChanged: {
        bored.stop(); arm.stop()
        armed = false
        keyed = open && !peel.held && !peel.session
        if (keyed) arm.start()
        if (open) since = true; else { scroll = 0; since = !resting }
        if (!open && guest && !peel.filing[guest.id]) guest = null             // (one that is already on its way in goes on)
    }

    // ───────────────────────── the notch ─────────────────────────
    readonly property Item notch: PeelState.notches[screenName] ?? null
    readonly property rect shape: notch ? Qt.rect(notch.x, notch.y, notch.width, notch.height)
                                        : Qt.rect(width / 2 - 70, ShellState.notchTopGap, 140, 28)
    readonly property real above: ShellState.notchTopGap
    readonly property bool hidden: peel.picking || !notch || !notch.seen       // under the picture, or gone from the screen
    // Is it because of this that it is not as it is at rest? (It may also be a panel, closing: that one is in the picture.)
    readonly property bool resting: near === 0 && fat === 0
        && Math.abs(shape.width - ShellState.restW - (Config.island ? 0 : 2 * Config.flare)) < 2
        && Math.abs(shape.height + above - ShellState.bandH) < 2
    onRestingChanged: if (resting && !open) since = false
    readonly property bool stirred: busy || since || near !== 0 || fat !== 0

    // It opens like a slot when a sticker is on its way, and swallows with a gulp. TopShell adds this to
    // the size of the notch. By hand: a SpringAnimation stands still while its target changes at every frame.
    readonly property real nearTo: peel.swallowing > 0 ? 1 : peel.sucking ? 0.5
        : peel.held && peel.held.phase === "held" && !open ? peel.pull : 0
    property real near: 0; property real nearing: 0
    property real fat: 0; property real fatting: 0
    readonly property real slotW: 116 * near + (26 - 16 * face.opacity) * fat
    readonly property real slotH: 22 * near + (13 - 5 * face.opacity) * fat
    function gulp(big) { fatting += big * 38 }
    FrameAnimation {
        running: al.near !== al.nearTo || al.nearing !== 0 || al.fat !== 0 || al.fatting !== 0
        onTriggered: {
            const dt = Math.min(0.033, frameTime)
            const home = al.nearTo === 0 && !al.busy         // done: back to its size, and no dancing about
            al.nearing += ((home ? 480 : 250) * (al.nearTo - al.near) - (home ? 43 : 21) * al.nearing) * dt
            al.near += al.nearing * dt
            if (Math.abs(al.nearTo - al.near) < 0.001 && Math.abs(al.nearing) < 0.01) { al.nearing = 0; al.near = al.nearTo }
            for (let i = 0; i < 4; i++) {
                al.fatting += (-(home ? 900 : 484) * al.fat - (home ? 60 : 20) * al.fatting) * dt / 4
                al.fat += al.fatting * dt / 4
            }
            if (Math.abs(al.fat) < 0.008 && Math.abs(al.fatting) < 0.25) al.fat = al.fatting = 0
        }
    }
    Component.onCompleted: PeelState.slotIs(screenName, al)
    Component.onDestruction: PeelState.slotGone(screenName, al)

    // ───────────────────────── where each one goes ─────────────────────────
    property var cards: []                   // { id, out, parts, of, part }, see PeelCards.js: the newest first
    property var guest: null                 // { id, box }: a sticker over it, or on its way in: there is a place for it already
    readonly property real tall: 138         // of a sticker on its page
    readonly property real wide: 168
    readonly property real gap: 20
    readonly property real pad: 30
    function fitOf(box) { return Cards.fit(box, wide, tall) }
    function turnOf(id) {                    // nobody sticks them quite straight
        let h = 7
        for (let i = 0; i < id.length; i++) h = (h * 31 + id.charCodeAt(i)) % 997
        return (h % 2 ? 1 : -1) * (0.03 + 0.05 * (h % 13) / 13)
    }
    // from the left: the middle of each one, its size and its box. In "", how long the row is
    readonly property var places: {
        const r = {}
        let x = 0
        const put = (id, box) => {
            const s = fitOf(box)
            r[id] = { x: x + box.w * s / 2, s: s, box: box }
            x += box.w * s + gap
        }
        if (guest && !cards.some(c => c.id === guest.id)) put(guest.id, guest.box)
        cards.forEach(c => put(c.id, Cards.box(c.parts)))
        r[""] = Math.max(0, x - gap)
        return r
    }
    readonly property real row: places[""]
    readonly property real view: Math.min(width * 0.66, Math.max(300, row + 2 * pad))      // how wide the notch is with it open
    readonly property real farthest: Math.max(0, row + 2 * pad - view)
    property real scroll: 0
    Behavior on scroll { NumberAnimation { duration: Appearance.mIn; easing.type: Easing.OutCubic } }
    function wheel(up) { scroll = Math.max(0, Math.min(farthest, scroll + (up ? -90 : 90))) }
    readonly property real firstX: (width - view) / 2 + pad - scroll + Math.max(0, (view - 2 * pad - row) / 2)
    readonly property real midY: above + PeelState.albumH / 2
    // …and where that leaves a sticker, on the screen: the middle of its first part, its size, its turn
    function spot(id) {
        const p = places[id]
        if (!p) return { x: peel.slotX, y: midY, s: 0.3, a: 0 }                // that page has just gone
        const t = turnOf(id), c = Math.cos(t) * p.s, s = Math.sin(t) * p.s
        const bx = p.box.x + p.box.w / 2, by = p.box.y + p.box.h / 2
        return { x: firstX + p.x - (bx * c - by * s), y: midY - (bx * s + by * c), s: p.s, a: t }
    }

    // ───────────────────────── the hand on it ─────────────────────────
    function covers(x, y) {
        return x >= shape.x - 4 && x < shape.x + shape.width + 4 && y >= 0 && y < shape.y + shape.height + 6
    }
    function cardAt(x, y) {
        if (!open || face.opacity < 0.6) return null
        for (let i = 0; i < pages.count; i++) {
            const it = pages.itemAt(i)
            if (!it || it.dealt < 1 || it.out || it.fall > 0) continue
            const q = it.leaf.mapFromItem(al, x, y)
            if (it.leaf.solid(q.x, q.y)) return it
        }
        return null
    }
    readonly property var under: open && !peel.held ? cardAt(peel.mx, peel.my) : null
    property var out: ({})                   // the ones that are in the hand now: id → true. Their page keeps the place
    property bool sudden: false
    function take(id, yes, now) {
        sudden = !!now
        const o = Object.assign({}, out)
        if (yes) o[id] = true; else delete o[id]
        out = o
    }

    // ───────────────────────── a new one ─────────────────────────
    property string fresh: ""                // it is not to be seen yet: the sticker itself is still landing there
    function add(card, landing) {
        fresh = landing ? card.id : ""
        cards = [card].concat(cards)
        if (guest && guest.id === card.id) guest = null
    }
    // it is there: what was on it comes off, one after the other, each to a place of its own
    property string dealing: ""
    function deal(id, parts) {
        if (fresh === id) fresh = ""
        if (!parts.length) return
        dealing = id
        const i = cards.findIndex(c => c.id === id)
        cards = cards.slice(0, i + 1).concat(parts, cards.slice(i + 1))
        dealing = ""
    }
    function slotOf(id) {
        for (let i = 0; i < pages.count; i++) { const it = pages.itemAt(i); if (it && it.card.id === id) return it }
        return null
    }
    function ready(id) { const it = slotOf(id); return !!it && it.leaf.ready }
    function toss(slot) { if (slot.fall === 0) slot.tossing.start() }          // off the page, and out of the album
    FileView {
        path: PeelState.album + "/album.json"
        blockLoading: true; printErrors: false
        onLoaded: { try { al.cards = JSON.parse(text()).cards } catch (e) { console.warn("peel: album.json: " + e) } }
    }

    // Nobody there: it closes. Not between one sticker and the next, nor before the hand has got to it.
    readonly property bool wanted: peel.overSlot || peel.swallowing > 0 || !!guest
        || (!!peel.held && peel.held.paged) || covers(peel.mx, peel.my)
    function stay() { if (open) bored.restart() }
    onWantedChanged: if (wanted) bored.stop(); else stay()
    Timer { id: bored; interval: 1600; onTriggered: if (!al.wanted) al.hide(); else restart() }

    // ───────────────────────── what is seen ─────────────────────────
    readonly property bool doubled: hidden && stirred
    onDoubledChanged: if (doubled) was.at = shape
    NotchShape {                             // the double: over the picture it is there at once, or there would be two of them
        id: twin
        x: al.shape.x; y: al.shape.y
        width: al.shape.width; height: al.shape.height
        visible: opacity > 0
        opacity: al.doubled || al.peel.picking && was.opacity < 1 ? 1 : 0
        Behavior on opacity { enabled: !al.peel.picking; NumberAnimation { duration: Appearance.mQuick } }
    }
    ShaderEffectSource {                     // what the notch had inside when the screen froze goes, and comes back, little by little
        id: was
        property rect at: Qt.rect(0, 0, 0, 0)
        readonly property real side: Config.island ? at.height / 2 : 2 * Config.flare       // without its corners
        x: at.x + side; y: at.y
        width: Math.max(1, at.width - 2 * side); height: Math.max(1, at.height)
        visible: al.peel.picking && twin.visible && opacity > 0
        sourceItem: visible ? al.peel.shotItem : null
        sourceRect: Qt.rect(x * al.peel.scale, y * al.peel.scale, width * al.peel.scale, height * al.peel.scale)       // in px of the picture
        opacity: al.doubled ? 0 : 1
        Behavior on opacity { enabled: al.peel.picking; NumberAnimation { duration: Appearance.mQuick } }
    }
    Item {
        id: inside
        readonly property bool whole: al.open && al.shape.height > PeelState.albumH * 0.98      // while it opens and closes, nothing sticks out of it
        readonly property real ear: Config.island ? 0 : Config.flare         // the inverted corners are not inside
        x: whole ? 0 : al.shape.x + ear; y: whole ? 0 : al.shape.y
        width: whole ? al.width : al.shape.width - 2 * ear; height: whole ? al.height : al.shape.height
        clip: !whole
        NotchLayer {                         // it comes and goes like every other face of the notch
            id: face
            active: al.open
            x: (al.width - al.view) / 2 - inside.x; y: al.above - inside.y
            width: al.view; height: PeelState.albumH
            Text {
                anchors.centerIn: parent
                visible: al.cards.length === 0 && !al.guest
                text: I18n.tr("Arrastra aquí lo que quieras guardar")
                color: Colors.label3
                font.family: Appearance.fontUI
                font.pixelSize: Appearance.fsS
            }
            Item {                           // from here on, px of the screen
                x: -(al.width - al.view) / 2; y: -al.above
                width: al.width; height: al.height
                Repeater {
                    id: pages
                    model: ScriptModel { values: al.cards; objectProp: "id" }
                    Slot { }
                }
            }
        }
    }

    component Slot: Item {
        id: slot
        required property var modelData
        readonly property var card: modelData
        readonly property alias leaf: leaf
        readonly property var place: al.places[card.id] ?? { x: 0, s: 0.1, box: { x: 0, y: 0, w: 1, h: 1 } }
        readonly property bool out: !!al.out[card.id]
        property real hot: al.under === slot ? 1 : 0
        Behavior on hot { NumberAnimation { duration: Appearance.mQuick; easing.type: Easing.OutQuad } }

        // Where its page is: the point of the screen its middle goes on, and from there its origin.
        property real px: al.firstX + place.x
        Behavior on px { enabled: al.open && face.opacity >= 1 && slot.dealt >= 1; NumberAnimation { duration: Appearance.mInScale; easing.type: Easing.OutCubic } }
        readonly property real s: place.s * (1 + 0.07 * hot)
        readonly property real a: al.turnOf(card.id) * (1 - 0.7 * hot)
        readonly property real bx: (place.box.x + place.box.w / 2) * s
        readonly property real by: (place.box.y + place.box.h / 2) * s
        readonly property real homeX: px - (bx * Math.cos(a) - by * Math.sin(a))
        readonly property real homeY: al.midY - (bx * Math.sin(a) + by * Math.cos(a))

        // The parts of one that has just been left there come off it one after the other, each to its place.
        property real dealt: 1
        property int nth: 1
        property var from: null
        readonly property bool coming: !!from && dealt < 1
        readonly property real e: 1 - Math.pow(1 - dealt, 3)
        SequentialAnimation {
            id: hop
            PauseAnimation { duration: 60 + (slot.nth - 1) * Appearance.mStagger }
            NumberAnimation { target: slot; property: "dealt"; from: 0.001; to: 1; duration: Appearance.mIn }
        }
        Component.onCompleted: {
            if (!card.of || al.dealing !== card.of) return
            const at = al.slotOf(card.of), parts = at.card.parts, o = Cards.middle(parts[card.part], Cards.poses(parts)[card.part])
            const t = at.rotation * Math.PI / 180, c = Math.cos(t) * at.s, s = Math.sin(t) * at.s
            nth = al.cards.filter(c => c.of === card.of).findIndex(c => c.id === card.id) + 1
            from = { x: at.x + o.x * c - o.y * s, y: at.y + o.x * s + o.y * c, s: at.s * o.s, a: t + o.a }
            dealt = 0
            hop.start()
        }

        // Thrown out: it falls off the page.
        property real fall: 0
        readonly property NumberAnimation tossing: NumberAnimation {
            target: slot; property: "fall"; from: 0.001; to: 1
            duration: Appearance.mInScale; easing.type: Easing.InQuad
            onFinished: al.peel.ctl.forget(slot.card.id)
        }

        x: coming ? from.x + (homeX - from.x) * e : homeX
        y: (coming ? from.y + (homeY - from.y) * e - Math.sin(Math.PI * e) * 26 : homeY) - 5 * hot + 150 * fall
        z: dealt < 1 ? 10 : hot > 0 ? 5 : 0
        rotation: (coming ? from.a + (a - from.a) * e : a) * 180 / Math.PI + 24 * fall * (a < 0 ? -1 : 1)
        transformOrigin: Item.TopLeft
        opacity: al.fresh === card.id || dealt <= 0 ? 0 : Math.min(1, 2 - 2 * fall)
        PeelPrint {
            id: leaf
            card: slot.card
            size: slot.coming ? slot.from.s + (slot.s - slot.from.s) * slot.e : slot.s
            opacity: slot.out ? 0 : 1
            Behavior on opacity { enabled: !al.sudden; NumberAnimation { duration: Appearance.mIn } }
        }
    }
}
