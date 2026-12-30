// PeelReel.qml — a picture that moved where it was goes on moving once it is off
// the screen. Its frames are side by side in one file, and this says which one
// to show now.
import QtQuick

Timer {
    // { film: "0,0,1,2,…", first, cols, rows, gap }. With no film, nothing moves.
    required property var of
    readonly property var order: of && of.film ? of.film.split(",") : null
    property int tick: 0
    readonly property int frame: order ? (of.first + tick) % order.length : 0
    readonly property vector4d cell: {
        if (!order) return Qt.vector4d(0, 0, 1, 1)
        const n = +order[frame]
        return Qt.vector4d(n % of.cols / of.cols, Math.floor(n / of.cols) / of.rows, 1 / of.cols, 1 / of.rows)
    }
    interval: order ? Math.max(16, of.gap) : 1000
    repeat: true
    onTriggered: if (order) tick++
}
