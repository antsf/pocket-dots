// PeelState.qml — what Peel.qml and the rest of the shell know of each other.
//
// The notch reads one half: it IS the sticker album, so it has to open like a
// slot when something comes near, swallow, and take the size of the album when
// it is open. The pieces of Peel read the other: their colours, that come out of
// the live palette, and where their files are.
pragma Singleton
import Quickshell
import QtQuick

Singleton {
    id: root

    // ───────────────────────── with the notch ─────────────────────────
    property bool on: false              // the screen is frozen, or about to be
    property int out: 0                  // stickers about, counting every screen
    signal pocket()                      // the notch was held down: all of them go in

    // By name of the output: the live notch (TopShell) and the album that lives
    // in it (PeelAlbum). They are the Items themselves and not copies of their
    // numbers, because both change at every frame while a sticker is on its way.
    property var notches: ({})
    property var slots: ({})
    function notchIs(name, item) { root.notches = root.put(root.notches, name, item) }
    function slotIs(name, item) { root.slots = root.put(root.slots, name, item) }
    // Unplugged and back at once, the new one may be here before the old one leaves.
    function notchGone(name, item) { if (root.notches[name] === item) root.notches = root.put(root.notches, name, null) }
    function slotGone(name, item) { if (root.slots[name] === item) root.slots = root.put(root.slots, name, null) }
    function put(map, name, item) {
        const m = Object.assign({}, map);
        if (item) m[name] = item; else delete m[name];
        return m;
    }
    // Size of the notch with the album open on that screen.
    readonly property int albumH: 190
    function albumW(name) { const s = root.slots[name]; return s ? Math.round(s.view) : 300 }

    // ───────────────────────── colours ─────────────────────────
    // The vinyl is white with a breath of the palette, and so is the paper that is
    // left behind. The breath comes from its lightest tone: any other one would
    // tint it instead.
    readonly property color lightest: [Colors.dim, Colors.c1, Colors.c2, Colors.c3, Colors.c4, Colors.c5]
        .reduce((a, b) => Colors.luminance(b) > Colors.luminance(a) ? b : a, Colors.fg)
    readonly property real hue: Math.max(0, lightest.hslHue)
    readonly property color paper: Qt.hsla(hue, Math.min(lightest.hslSaturation, 0.30), 0.955, 1)
    readonly property color under: Qt.hsla(hue, Math.min(lightest.hslSaturation, 0.22), 0.895, 1)
    // The white edge of a sticker that size.
    function rim(w, h) { return Math.max(2.2, Math.min(6, Math.sqrt(w * h) * 0.03)) }

    // ───────────────────────── movement ─────────────────────────
    // Everything uses the steps of Appearance.qml. These two are scenes, like the
    // wallpaper transitions: nothing moves, something goes over the whole screen.
    readonly property int msWave: 1050       // the wave that freezes it
    readonly property int msLeave: 480       // the light coming back

    // ───────────────────────── files ─────────────────────────
    readonly property string home: Quickshell.env("HOME")
    readonly property string data: (Quickshell.env("XDG_DATA_HOME") || home + "/.local/share") + "/peel"
    readonly property string state: (Quickshell.env("XDG_STATE_HOME") || home + "/.local/state") + "/peel"
    readonly property string run: Quickshell.env("XDG_RUNTIME_DIR") + (Quickshell.env("PEEL_ONLY") ? "/peel-test" : "/peel")      // (a second one must not tidy up what the first one has out)
    readonly property string album: data + "/album"
    function url(path) { return "file://" + String(path).split("/").map(encodeURIComponent).join("/") }

    // A cut is two pictures: STEM.png, what is seen, and its map. In memory the map
    // is written fast; one that is kept, small.
    function lasts(stem) { return stem.startsWith(album + "/") || stem.startsWith(state + "/") }
    function picOf(stem) { return url(stem + ".png") }
    function mapOf(stem) { return url(stem + (lasts(stem) ? "-map.png" : ".ppm")) }

    // Qt keeps compiled shaders by URL: a new version needs a new name.
    // To compile them: tools/peel-shaders.sh
    readonly property int shaderVersion: 1
    function shader(name) { return Qt.resolvedUrl("shaders/peel-" + name.replace(".", ".v" + shaderVersion + ".") + ".qsb") }
}
