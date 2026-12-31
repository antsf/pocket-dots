// PeelSheet.qml — a piece of vinyl, as peel-sheet.vert and .frag want it. Unless
// told otherwise, it is lying flat.
import QtQuick

ShaderEffect {
    property var map                         // how far each pixel is from the outline
    property var pic
    property var alive: pic                  // what the window shows now, if it was one…
    property real fresh: 0                   // …and how much of that is seen
    property real tucked: 0                  // is part of it behind something else?
    property real freed: 99999               // up to here it has come out from there
    property real side: 0                    // -1 both faces, 0 the front, 1 the back
    property real soft: 0                    // more than 0: it is a shadow, this blurred
    property real fold: 99999                // where it folds over, px from its middle along foldDir
    property real roll: 0                    // how thick the roll is
    property real lift: 0                    // off the screen: 0 … 1
    property real time: 0
    property real ref: 100                   // px at which it is as bent as it gets
    property real range: 28                  // px of distance there are in the map
    property real border: 0                  // the white edge
    property real gloss: 0                   // the glint that crosses it once it is down
    property size size: Qt.size(width, height)
    property point grab: Qt.point(0, 0)
    property vector2d pull: Qt.vector2d(0, 0)
    property vector2d foldDir: Qt.vector2d(1, 0)
    property real ceiling: 9                 // nothing of it is drawn above this (9: no limit)
    property color paper: PeelState.paper
    property vector4d cell: Qt.vector4d(0, 0, 1, 1)
    cullMode: ShaderEffect.NoCulling
    vertexShader: PeelState.shader("sheet.vert")
    fragmentShader: PeelState.shader("sheet.frag")
}
