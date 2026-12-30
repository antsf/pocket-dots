#version 440
// A vinyl sheet. It can be rolled back from one edge (the peel) and, once in the hand, it bends
// behind the movement: what is far from the fingers arrives late.
layout(location = 0) in vec4 qt_Vertex;
layout(location = 1) in vec2 qt_MultiTexCoord0;
layout(location = 0) out vec2 uv;
layout(location = 1) out float past;     // px beyond the fold, measured on the flat sheet
layout(location = 3) out float high;     // where on the screen, 1 at the top
layout(location = 4) out float rim;      // the turn at which the other face begins to be seen (see peel-page.vert)
layout(location = 2) out float slope;    // how much this bit leans towards (+) or away from the light
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix; float qt_Opacity;
    float fold; float roll; float lift; float time; float range; float border; float soft; float gloss; float side; float fresh; float tucked; float freed; float ref; float ceiling;
    vec2 size; vec2 grab; vec2 pull; vec2 foldDir; vec4 paper; vec4 cell;
};
const float PI = 3.14159265;
void main() {
    uv = qt_MultiTexCoord0;
    vec2 p = qt_Vertex.xy, d = p - grab;
    past = dot(p - size * .5, foldDir) - fold;

    float far = min(length(d) / ref, 1.6), speed = length(pull);
    vec2 dir = speed > .001 ? pull / speed : vec2(0.0, 1.0);
    float lag = min(speed, 1.4), bend = lift * far * far;
    float ripple = sin(time * 14.0 - far * 5.0) * min(1.0, lag);
    vec2 q = p - dir * lag * bend * ref * .16 + vec2(-dir.y, dir.x) * ripple * bend * ref * .022;
    slope = clamp((dot(d / ref, dir) * lag * .8 + ripple * far * .30) * lift, -1.0, 1.0);

    float z = 0.0;
    if (past > 0.0 && roll > .5) {
        float a = past / roll;
        float along = a < PI ? roll * sin(a) : PI * roll - past;
        z = a < PI ? roll * (1.0 - cos(a)) : 2.0 * roll;
        q += foldDir * (along - past);
    }
    vec2 lean = (q - size * .5) * .0011 - vec2(0.0, .16);            // what comes up comes towards you
    rim = PI * .5 + atan(dot(lean, foldDir));
    q += lean * z;
    q = grab + (q - grab) * (1.0 + .045 * lift);
    gl_Position = qt_Matrix * vec4(q, qt_Vertex.zw);
    high = gl_Position.y;
}
