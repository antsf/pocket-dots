// PeelThing.qml — one thing the eye has found on the frozen screen: the white
// edge that makes it a sticker, and the paper it leaves behind once it is taken.
import QtQuick

ShaderEffect {
    id: it
    required property var peel
    required property var modelData          // { id, map, x, y, w, h, area, len, quiet, within }
    readonly property int tid: modelData.id
    readonly property bool isHot: peel.hot === tid && !peel.held
    readonly property bool isGone: !!peel.taken[tid]

    x: modelData.x / peel.scale; y: modelData.y / peel.scale
    width: modelData.w / peel.scale; height: modelData.h / peel.scale
    z: -modelData.area                       // the small ones on top

    // ── the pens leave when the wave gets there ──
    readonly property real dist: {
        const dx = Math.max(x - peel.fromX, 0, peel.fromX - x - width)
        const dy = Math.max(y - peel.fromY, 0, peel.fromY - y - height)
        return Math.sqrt(dx * dx + dy * dy)
    }
    readonly property bool reached: mapImg.status === Image.Ready && peel.wave * peel.reach > dist
    onReachedChanged: if (reached && t === 0 && !shy) { if (modelData.within) inner.start(); else pens.start() }
    Timer { id: inner; interval: Appearance.mIn; onTriggered: if (it.t === 0) pens.start() }     // first the window, then what is in it
    onIsHotChanged: if (isHot && t === 0 && mapImg.status === Image.Ready) pens.start()
    NumberAnimation {
        id: pens
        target: it; property: "t"; from: 0.001; to: 1
        duration: Math.max(Appearance.mInScale, Math.min(Appearance.mShape * 1.3, 240 + it.len * 0.10))
        easing.type: Easing.InOutSine
    }

    // Parts of something else, bits of the background and whatever is found once the
    // wave has gone by keep quiet: their edge shows only under the pointer. Nothing
    // lights up by itself away from the hand. (What is in a window may take a moment
    // more, the first time: the eye has to wake up.)
    property bool late: false
    Component.onCompleted: late = peel.wave >= 1 && (!modelData.within || Date.now() - peel.waved > 700)
    readonly property bool shy: !!modelData.quiet || late
    property real shown: isGone ? 1 : peel.hidden[tid] || (shy && !isHot) ? 0 : 1
    Behavior on shown { NumberAnimation { duration: Appearance.mQuick } }
    visible: t > 0
    opacity: shown

    // ── what peel-thing.frag reads ──
    Image { id: mapImg; visible: false; asynchronous: true; cache: false; source: PeelState.url(it.modelData.map) }
    property var map: mapImg
    property var shot: peel.shotItem
    property vector4d box: Qt.vector4d(x / peel.width, y / peel.height, width / peel.width, height / peel.height)
    property size size: Qt.size(width, height)
    property size screen: Qt.size(peel.width, peel.height)
    property real range: 28 / peel.scale
    property real len: modelData.len / peel.scale
    property real rim: PeelState.rim(Math.max(1, width - 72 / peel.scale), Math.max(1, height - 72 / peel.scale))
    property real t: 0                       // how far the pens have got
    property real gone: isGone ? 1 : 0
    property real hot: isHot ? 1 : 0
    Behavior on hot { NumberAnimation { duration: Appearance.mQuick; easing.type: Easing.OutQuad } }
    property point exit: Qt.point(peel.exitX, peel.exitY)
    property real leave: peel.leave
    property color paper: PeelState.paper
    property color under: PeelState.under
    // While it peels, what is still behind something else is not a hole yet: where the
    // sheet that is coming off says it is not.
    readonly property var by: { const s = peel.takers[tid]; return s && s.tucked > 0 ? s : null }
    property var tuck: by ? by.mapOf : mapImg
    property vector4d tuckBox: by ? Qt.vector4d((x - by.modelData.x) / by.modelData.w, (y - by.modelData.y) / by.modelData.h,
                                                width / by.modelData.w, height / by.modelData.h) : Qt.vector4d(0, 0, 1, 1)
    property size tuckSize: by ? Qt.size(by.modelData.w, by.modelData.h) : Qt.size(1, 1)
    property vector2d foldDir: by ? by.foldDir : Qt.vector2d(1, 0)
    property real freed: by ? by.freed : -99999
    property real tucked: by ? by.tucked : 0
    fragmentShader: PeelState.shader("thing.frag")
}
