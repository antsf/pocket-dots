#version 440
// The whole frozen screen as one sheet, rolled back from wherever the hand pulls.
layout(location = 0) in vec4 qt_Vertex;
layout(location = 1) in vec2 qt_MultiTexCoord0;
layout(location = 0) out vec2 qt_TexCoord0;
layout(location = 1) out float past;     // px beyond the fold, measured on the flat sheet
layout(location = 2) out float rim;      // the turn at which the other face begins to be seen
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix; float qt_Opacity;
    float fold; float roll; float side; float lead;
    vec2 size; vec2 dir; vec4 paper;
};
const float PI = 3.14159265;
void main() {
    qt_TexCoord0 = qt_MultiTexCoord0;
    vec2 p = qt_Vertex.xy, q = p;
    past = dot(p - size * .5, dir) - fold;
    float z = 0.0;
    if (side < 0.0) past = 0.0;                                       // the shadow lies flat
    if (past > 0.0) {
        float a = past / roll;
        q += dir * ((a < PI ? roll * sin(a) : PI * roll - past) - past);
        z = a < PI ? roll * (1.0 - cos(a)) : 2.0 * roll;
    }
    vec2 lean = (q - size * .5) * .00055 - vec2(0.0, .10);           // what comes up comes towards you…
    rim = PI * .5 + atan(dot(lean, dir));                            // …and goes on moving outwards a little after it has started to come back
    q += lean * z;
    gl_Position = qt_Matrix * vec4(q, qt_Vertex.zw);
}
