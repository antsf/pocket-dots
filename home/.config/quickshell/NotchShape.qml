// NotchShape.qml — the black body of the notch, in its two styles: the pill
// loose from the edge (island) and the one stuck to it, with the MacBook's
// inverted top corners (notch).
//
// It was drawn inside TopShell until the notch needed a double: with the screen
// frozen (Peel.qml) the real one is underneath, covered by the picture, and what
// comes and goes from the sticker album has to go through a notch that can be
// seen. One definition, so the two can never be told apart.
//
// Whoever uses it gives it the size of the whole notch. In notch style that
// includes the `flare` on each side, where the inverted corners are.
import QtQuick
import QtQuick.Shapes

Item {
    id: body

    readonly property bool island: Config.island
    readonly property color tint: Colors.notchTint(Config.notchColor)
    readonly property real fl: Config.flare
    readonly property real rb: Math.max(6, Math.min(Config.roundMax, height - fl - 1))

    // ---- island mode: a pill rounded on all four sides ----
    Rectangle {
        anchors.fill: parent
        visible: body.island
        radius: Math.min(Config.roundMax, height / 2)
        color: body.tint
    }

    // ---- notch mode: top corners INVERTED against the edge ----
    Shape {
        anchors.fill: parent
        visible: !body.island
        preferredRendererType: Shape.CurveRenderer
        antialiasing: true

        ShapePath {
            id: sp
            fillColor: body.tint
            strokeWidth: 0
            strokeColor: "transparent"

            readonly property real fl: body.fl
            readonly property real rb: body.rb
            readonly property real w: body.width - 2 * body.fl
            readonly property real h: body.height
            readonly property real k: 0.5523
            readonly property real ik: 1 - k

            startX: 0; startY: 0
            // inverted top-left corner
            PathCubic {
                control1X: sp.fl * sp.k; control1Y: 0
                control2X: sp.fl;        control2Y: sp.fl * sp.ik
                x: sp.fl;                y: sp.fl
            }
            PathLine { x: sp.fl; y: sp.h - sp.rb }
            PathCubic {
                control1X: sp.fl;                 control1Y: sp.h - sp.rb * sp.ik
                control2X: sp.fl + sp.rb * sp.ik; control2Y: sp.h
                x: sp.fl + sp.rb;                 y: sp.h
            }
            PathLine { x: sp.fl + sp.w - sp.rb; y: sp.h }
            PathCubic {
                control1X: sp.fl + sp.w - sp.rb * sp.ik; control1Y: sp.h
                control2X: sp.fl + sp.w;                 control2Y: sp.h - sp.rb * sp.ik
                x: sp.fl + sp.w;                         y: sp.h - sp.rb
            }
            PathLine { x: sp.fl + sp.w; y: sp.fl }
            // inverted top-right corner
            PathCubic {
                control1X: sp.fl + sp.w;                control1Y: sp.fl * sp.ik
                control2X: sp.fl + sp.w + sp.fl * sp.k; control2Y: 0
                x: sp.fl + sp.w + sp.fl;                y: 0
            }
            PathLine { x: 0; y: 0 }
        }
    }
}
