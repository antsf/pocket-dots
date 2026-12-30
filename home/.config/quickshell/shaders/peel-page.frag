#version 440
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 1) in float past;
layout(location = 2) in float rim;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix; float qt_Opacity;
    float fold; float roll; float side; float lead;
    vec2 size; vec2 dir; vec4 paper;
};
layout(binding = 1) uniform sampler2D pic;
const float PI = 3.14159265;
void main() {
    vec2 uv = qt_TexCoord0;
    float a = clamp(past / roll, 0.0, PI), s = dot((uv - .5) * size, dir);
    if (side < 0.0) {                                                // the shadow of the roll on what is under the sheet
        float d = s - fold - roll * .55;
        fragColor = vec4(0.0, 0.0, 0.0, .50 * exp(-max(d, 0.0) / (roll * .75)) * step(-roll * .55, d)) * qt_Opacity;
        return;
    }
    bool back = a > rim;
    a = back ? PI - (PI - a) / (PI - rim) * PI * .5 : a / rim * PI * .5;      // (the light goes by what is seen: at the edge both faces are the same line)
    if ((side > .5) != back) discard;
    vec3 art = texture(pic, uv).rgb, col;
    if (back) {
        col = mix(paper.rgb, art, .05) * mix(.52, 1.0, smoothstep(PI * .5, PI, a));
        col += .18 * exp(-pow((a - 2.2) / .32, 2.0));
        col *= 1.0 - .07 * smoothstep(0.0, size.x, past);
    } else {
        col = art * (1.0 - .45 * sin(a)) + .20 * exp(-pow((a - .60) / .24, 2.0)) * step(.001, a);
        col = mix(col, paper.rgb * .52, smoothstep(PI * .38, PI * .5, a));        // seen edge on, both faces are the same line
        col *= 1.0 - .40 * exp(-max(lead - s, 0.0) / 46.0) * step(past, 0.0);     // and the shadow of the part that has turned over
    }
    vec2 e = min(uv, 1.0 - uv) * size;
    float edge = past > 0.0 ? clamp(min(e.x, e.y) + .5, 0.0, 1.0) : 1.0;
    if (a > 0.0 && a < PI) edge *= clamp(roll * (1.0 - sin(a)) + .35, 0.0, 1.0);
    fragColor = vec4(col, 1.0) * edge * qt_Opacity;
}
