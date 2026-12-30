// PeelPrint.qml — a sticker lying flat with everything that was stuck on it: on
// a page of the album, or on the wallpaper. Its origin is the middle of the
// first of its parts, and `size` is px of the screen for each px of its own.
import QtQuick
import "PeelCards.js" as Cards

Item {
    id: pr
    required property var card               // see PeelCards.js
    property real size: 1
    readonly property var poses: Cards.poses(card.parts)
    property int loaded: 0
    readonly property bool ready: loaded >= card.parts.length * 2
    scale: size
    transformOrigin: Item.TopLeft

    Repeater {
        model: pr.card.parts.length
        Item {
            id: one
            required property int index
            readonly property var p: pr.card.parts[index]
            readonly property var at: pr.poses[index]
            readonly property real k: Math.max(0.02, at.s * pr.size)
            x: at.x - p.gx; y: at.y - p.gy
            width: p.w; height: p.h
            z: index
            transform: [
                Rotation { origin.x: one.p.gx; origin.y: one.p.gy; angle: one.at.a * 180 / Math.PI },
                Scale { origin.x: one.p.gx; origin.y: one.p.gy; xScale: one.at.s; yScale: one.at.s }
            ]
            Image {
                id: map
                visible: false; asynchronous: true; mipmap: true
                source: PeelState.mapOf(one.p.stem)
                onStatusChanged: if (status === Image.Ready) pr.loaded++
            }
            Image {
                id: pic
                visible: false; asynchronous: true; mipmap: true
                source: PeelState.picOf(one.p.stem)
                onStatusChanged: if (status === Image.Ready) pr.loaded++
            }
            PeelReel { id: reel; of: one.p; running: !!order && pr.visible && pr.opacity > 0 }
            Loader {
                id: live
                active: !!one.p.cls && pr.visible
                sourceComponent: PeelMirror { width: one.p.w; height: one.p.h; was: one.p.was || ""; cls: one.p.cls; density: one.p.k || 1 }
            }
            ShaderEffectSource {
                id: liveTex
                visible: false
                width: one.p.w; height: one.p.h
                sourceItem: live.item; hideSource: true; live: true; mipmap: true
            }
            PeelSheet {                      // its shadow
                x: 1 / one.k; y: 2 / one.k
                width: one.p.w; height: one.p.h
                map: map; pic: pic; cell: reel.cell
                side: -1; soft: Math.min(24, 3 / one.k); border: face.border
                range: Cards.range(one.p)
                paper: Qt.rgba(0, 0, 0, 0.42)
            }
            PeelSheet {
                id: face
                readonly property bool lives: !!live.item && live.item.has
                width: one.p.w; height: one.p.h
                map: map; pic: pic; cell: reel.cell
                alive: lives ? liveTex : pic; fresh: lives ? 1 : 0
                range: Cards.range(one.p)
                border: Math.min(14, PeelState.rim(one.p.w - 2 * Cards.air(one.p), one.p.h - 2 * Cards.air(one.p)) / one.k)
            }
        }
    }

    // As the eye wants them, with this lying at x y of a screen of that scale: for each part,
    // [STEM, px, py, gx, gy, turn, size], in px of the screen and of the picture.
    function spread(x, y, turn, scale) {
        const c = Math.cos(turn) * size, s = Math.sin(turn) * size
        return card.parts.map((p, i) => {
            const o = poses[i], k = p.k || 1
            return [p.stem, (x + o.x * c - o.y * s) * scale, (y + o.x * s + o.y * c) * scale,
                    p.gx * k, p.gy * k, turn + o.a, size * o.s * scale / k]
        })
    }
    // Is there anything of it there (from its middle, in its own px)?
    function solid(x, y) {
        return card.parts.some((p, i) => {
            const o = poses[i], c = Math.cos(-o.a) / o.s, s = Math.sin(-o.a) / o.s, dx = x - o.x, dy = y - o.y
            return Cards.solid(p.grid, p.gx + dx * c - dy * s, p.gy + dx * s + dy * c, p.w, p.h)
        })
    }
}
