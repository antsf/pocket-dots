// Peel.qml — peel things off the screen.
//
// Super+S and the screen freezes: a wave leaves the pointer and every thing on
// it gets the white edge of a sticker. Take one and it comes off like vinyl; let
// go and it sticks where you leave it. The wheel makes it bigger or smaller,
// throw it and it is gone. Escape, or a click where there is nothing, and the
// screen comes back; the stickers stay.
//
//   · Over a window, it goes with the window. On the wallpaper, it is behind them
//     all. Tomorrow they are still there.
//   · The notch is the album: what is left on it is saved, and can be taken out
//     again as many times as you like (Super+Alt+S, or carry something there; a
//     right click tears a page out). Hold it down and it swallows everything
//     that is stuck about.
//   · Pull at the bare wallpaper and the whole screen comes off, like a
//     tablecloth, with another one of ~/Pictures/wallpapers underneath.
//
// Who is who: this file has the shortcut, the session and the eye. PeelWindow is
// what there is on each screen: PeelThing (what has been found), PeelSticker
// (what is off the screen), PeelPage (the tablecloth) and PeelAlbum (the notch).
// PeelDesk is what is behind the windows. PeelSheet, PeelPrint, PeelReel and
// PeelMirror are how a sticker is drawn, PeelFollow where the windows are,
// PeelState what the rest of the shell has to know, and PeelCards.js the sums.
//
// The eye is scripts/peel-eye.py: it finds the things and cuts them out. It is
// started the first time, it is told to look at each screenshot, and it is
// dismissed after three minutes without use. `peel install` sets it up.
//
// IPC: qs ipc call peel toggle|stop|album|pocket|clear|state
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import QtQuick

Scope {
    id: root

    // Test hook, like the one of WallpaperFx: a second qs on virtual outputs (PEEL_ONLY=A,B), that
    // leaves the keyboard and the shortcut alone.
    readonly property var only: (Quickshell.env("PEEL_ONLY") || "").split(",").filter(n => n)
    readonly property bool testing: only.length > 0

    // ───────────────────────── one session ─────────────────────────
    property string mode: "off"              // off → shot → on → leaving → off
    property string output: ""               // the screen it is on
    property int shotN: 0
    readonly property string shotPath: PeelState.run + "/shot-" + shotN % 2 + ".ppm"
    property real fromX: 0; property real fromY: 0           // where the pointer was
    property int found: 0
    property bool scanned: false
    // what the windows hear: a new picture, and what the eye says of it
    signal begin()
    signal thing(var d)
    signal hotIs(int id, bool yet)
    signal cut(var d)
    signal hide(var ids)
    signal touch(int n, int on)
    signal plate(string path)
    signal papered(string path)
    signal hung(string output)
    signal saved(var d)
    signal unsaved(string id)                // it could not be; "": nor any other that was on its way
    signal pinned(string stem, string to)
    signal forgot(string id)

    function start() {
        if (mode !== "off") { stop(); return }
        const names = windows.map(w => w.modelData.name)
        if (!names.length) return
        output = names.includes(ShellState.focusedMon) ? ShellState.focusedMon : names[0]
        // a panel that is closing (the launcher this may have been called from) would come out in the picture: a moment
        const notch = PeelState.notches[output]
        if (ShellState.panel === "" && notch && notch.seen && ++waited < 12
                && Math.abs(notch.height + ShellState.notchTopGap - ShellState.notchH) > 3) { soon.restart(); return }
        waited = 0
        shotN++
        found = 0; scanned = false
        mode = "shot"
        idle.stop()
        // `head`: the size of the picture is in its second line, and with it the scale of the screen
        shoot.command = ["sh", "-c", '[ -x "$1" ] || exit 3; mkdir -p "$2" && hyprctl cursorpos && grim -t ppm -o "$3" "$4" && head -n 2 "$4" | tail -n 1',
                         "peel", eye.command[0], PeelState.run, output, shotPath]
        shoot.running = true
    }
    property int waited: 0
    Timer { id: soon; interval: 50; onTriggered: root.start() }
    function stop() { if (mode === "on" || mode === "shot") mode = "leaving" }
    function finish() {                      // at once: the whole sheet was pulled off
        mode = "off"
        if (missing) { missing = false; noEye() }
    }
    function fail() {
        mode = "off"
        ShellState.toast(Icons.peel, I18n.tr("No se ha podido capturar la pantalla"))
    }
    property bool missing: false             // it has not even opened: a set-up that was cut short
    function noEye() { ShellState.toast(Icons.peel, I18n.tr("Falta el ojo. En una terminal: {0}", "peel install")) }
    onModeChanged: {
        if (mode === "on" && ShellState.panel !== "album") ShellState.closePanel()     // it is in the picture now, and what is in it comes off as well
        if (mode === "leaving") leaving.restart()
        if (mode === "leaving" || mode === "off") tell(["rest"])
        if (mode === "off") { idle.restart(); tidy() }
    }
    // The cuts are in memory, and only the ones that somebody still has are worth it.
    function tidy() { tell(["tidy", windows.reduce((r, w) => r.concat(w.stems()), [])]) }
    Timer { id: leaving; interval: PeelState.msLeave + 20; onTriggered: root.finish() }

    Process {
        id: shoot
        stdout: StdioCollector { id: said }
        onExited: code => {
            if (root.mode !== "shot") return                 // it was called off meanwhile
            if (code === 3) {
                root.mode = "off"
                root.noEye()
                return
            }
            const s = Quickshell.screens.find(s => s.name === root.output), w = root.windowOf(root.output)
            const at = said.text.match(/(-?\d+),\s*(-?\d+)/), size = said.text.trim().split("\n").pop().match(/^(\d+) (\d+)$/)
            if (code !== 0 || !at || !size || !s || !w) { root.fail(); return }
            const k = size[1] / s.width
            root.fromX = Math.max(0, Math.min(s.width, at[1] - s.x)); root.fromY = Math.max(0, Math.min(s.height, at[2] - s.y))
            if (!eye.running) eye.running = true
            root.begin()
            root.tell(["look", root.shotPath, Math.round(root.fromX * k), Math.round(root.fromY * k), root.output, w.footprints(), root.away(), w.desk.hanging])
        }
    }

    // ───────────────────────── the screens ─────────────────────────
    Variants {
        id: screens
        model: Quickshell.screens.filter(s => !root.testing || root.only.includes(s.name))
        PeelWindow { ctl: root }
    }
    readonly property var windows: screens.instances
    readonly property var carrier: windows.find(w => w.carrying && w.held) ?? null         // the one with a sticker in the hand and no button down
    readonly property bool carrying: !!carrier
    function windowOf(name) { return windows.find(w => w.modelData.name === name) ?? null }
    function windowAt(X, Y) { return windows.find(w => w.has(X, Y)) ?? null }
    property int tickets: 0
    function ticket() { return ++tickets }

    Connections {
        target: Quickshell
        function onScreensChanged() { if (root.mode !== "off") root.finish() }
    }

    // ───────────────────────── with the notch ─────────────────────────
    Binding { target: PeelState; property: "on"; value: root.mode !== "off" }
    Binding { target: PeelState; property: "out"; value: root.windows.reduce((n, w) => n + w.count + w.desk.count, 0) }
    Connections {
        target: PeelState
        function onPocket() { root.windows.forEach(w => w.pocketAll()) }
    }
    Connections {                            // the notch has something to say, and with the screen frozen it is under the picture
        target: ShellState
        function onPanelChanged() { if (root.mode === "on" && ShellState.panel !== "" && ShellState.panel !== "album") root.stop() }
        function onBtAskingChanged() { if (ShellState.btAsking) root.stop() }
    }

    // ───────────────────────── what is off the screen ─────────────────────────
    // A window in the hand is the window, not a picture of it: the real one keeps out of sight until its
    // sticker is put away. A tag, and a rule for whoever has it (hyprland.lua): without the tag it is
    // exactly as it was. And a picture that came out of a terminal goes back to it.
    function ghost(addr, yes) {
        if (addr) Hyprland.dispatch("hl.dsp.window.tag({ tag = '" + (yes ? "+" : "-") + "peeled', window = 'address:" + addr + "' })")
    }
    function parts() { return windows.reduce((r, w) => r.concat(w.parts()), []) }
    function away() { return parts().map(p => p.addr).filter(a => a) }
    function settle(addr, back) {            // one less: was it the last one of that window, or of that picture?
        const all = parts()
        if (addr && !all.some(p => p.addr === addr)) ghost(addr, false)
        if (back && !all.some(p => p.back === back)) need(["back", back])
    }
    Process {                                // one that was out of sight when the shell went away
        command: ["hyprctl", "-j", "clients"]
        running: !root.testing
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    JSON.parse(text).filter(c => (c.tags || []).some(t => t.replace("*", "") === "peeled")).forEach(c => root.ghost(c.address, false))
                } catch (e) { }
            }
        }
    }

    // ───────────────────────── the wallpaper underneath ─────────────────────────
    // The eye picks it when it has finished looking, so that by the time somebody pulls it is decoded and its
    // characters cut out. Once the screen has come off it is what is seen; set-wallpaper.sh does the rest
    // behind it: awww, the palette and everything that goes with it.
    property var hanging: []
    function hang(path) {
        if (!path || testing) return         // it was pulled before there was another one: the same is still there. (And a test leaves his alone)
        hanging = hanging.concat([[output, path]])
        if (!hanger.running) hangNext()
    }
    function hangNext() {
        if (!hanging.length) return
        const [output, path] = hanging[0]
        hanger.command = [PeelState.home + "/.config/hypr/set-wallpaper.sh", "--ya-puesto", output, path]
        hanger.running = true
    }
    Process {
        id: hanger
        onExited: {
            const [output] = root.hanging[0]
            root.hanging = root.hanging.slice(1)
            if (!root.hanging.some(h => h[0] === output)) root.hung(output)
            root.hangNext()
        }
    }

    // ───────────────────────── the eye ─────────────────────────
    property bool eyeUp: false
    property var queue: []
    function need(msg) {                     // with no screen to look at: an album page, a copy on the disk…
        if (!eye.running) eye.running = true
        if (mode === "off") idle.restart()
        tell(msg)
    }
    function tell(msg) {
        if (eyeUp) eye.write(JSON.stringify(msg) + "\n")
        else if (eye.running) queue.push(msg)
    }
    function forget(id) { need(["forget", id]); forgot(id) }
    Process {
        id: eye
        command: [PeelState.data + "/venv/bin/python", Quickshell.shellPath("scripts/peel-eye.py")]
        stdinEnabled: true
        stdout: SplitParser { onRead: line => root.hear(line) }
        stderr: SplitParser { onRead: line => console.warn("peel-eye: " + line) }
        onRunningChanged: {
            if (running) return
            if (root.mode === "on" || root.mode === "shot") { root.missing = !root.eyeUp; root.stop() }      // it has died with the screen frozen
            root.eyeUp = false; root.queue = []
            root.unsaved("")
        }
    }
    Timer { id: idle; interval: 180000; onTriggered: if (root.mode === "off") eye.running = false }
    function hear(line) {
        let d
        try { d = JSON.parse(line) } catch (e) { return }
        switch (d.ev) {
        case "up":     eyeUp = true; tidy(); const q = queue; queue = []; q.forEach(tell); break
        case "thing":  found++; thing(d); break
        case "plate":  plate(d.path); break
        case "paper":  papered(d.path); break
        case "at":     hotIs(d.id, !!d.yet); break
        case "cut":    cut(d); break
        case "hide":   hide(d.ids); break
        case "touch":  touch(d.n, d.on); break
        case "saved":  saved(d); break
        case "unsaved": unsaved(d.id); break
        case "pinned": pinned(d.stem, d.to); break
        case "done":   scanned = true; break
        case "error":  console.warn("peel-eye: " + d.on + ": " + d.what); break
        }
    }

    // ───────────────────────── shortcut and IPC ─────────────────────────
    GlobalShortcut {
        name: root.testing ? "peel-test" : "peel"
        description: "Peel things off the screen"
        onPressed: root.start()
    }
    IpcHandler {
        target: "peel"
        function toggle(): void { root.start(); }
        function stop(): void { root.stop(); }
        function album(): void { ShellState.togglePanel("album"); }
        function pocket(): void { PeelState.pocket(); }
        // Without the ceremony, and also what is on the other workspaces.
        function clear(): void { root.windows.forEach(w => w.clear()); }
        function state(): string {
            return JSON.stringify({ mode: root.mode, output: root.output, found: root.found, scanned: root.scanned,
                                    out: PeelState.out, album: ShellState.panel === "album", eye: root.eyeUp });
        }
    }
}
