#version 440
layout(location = 0) in vec2 uv;
layout(location = 1) in float past;
layout(location = 2) in float slope;
layout(location = 3) in float high;
layout(location = 4) in float rim;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix; float qt_Opacity;
    float fold; float roll; float lift; float time; float range; float border; float soft; float gloss; float side; float fresh; float tucked; float freed; float ref; float ceiling;
    vec2 size; vec2 grab; vec2 pull; vec2 foldDir; vec4 paper; vec4 cell;
};
layout(binding = 1) uniform sampler2D map;       // R: distance to the outline, G: what a window was hiding
layout(binding = 2) uniform sampler2D pic;
layout(binding = 3) uniform sampler2D alive;     // the window itself, if it was one: it goes on living in the hand
const float PI = 3.14159265;
void main() {
    vec2 at = cell.xy + uv * cell.zw;                                // which of its frames, if it moves
    float a = roll > .5 ? clamp(past / roll, 0.0, PI) : 0.0;
    bool back = a > rim;
    if (side >= 0.0 && (side > .5) != back || high > ceiling) discard;
    float sd = (texture(map, at).r - .5) * 2.0 * range + border;
    float seen = a > 0.0 ? 1.0 : 1.0 - tucked * texture(map, at).g * smoothstep(0.0, 14.0, freed - past - fold);     // still glued behind a window: only what rolls up comes out
    if (soft > .5) {                                                 // the shadow: the same sheet, out of focus
        fragColor = vec4(0.0, 0.0, 0.0, smoothstep(-soft, soft * .8, sd - border * .5) * paper.a * seen) * qt_Opacity;
        return;
    }
    float body = clamp(sd + .5, 0.0, 1.0) * seen;
    a = back ? PI - (PI - a) / (PI - rim) * PI * .5 : a / rim * PI * .5;      // the light goes by what is seen
    if (roll > .5 && a > 0.0 && a < PI) body *= clamp(roll * (1.0 - sin(a)) + .4, 0.0, 1.0);
    vec4 c = mix(texture(pic, at), texture(alive, uv), fresh);
    vec3 art = c.rgb / max(c.a, .004), col;
    if (back) {
        float up = smoothstep(PI * .5, PI, a);
        col = mix(paper.rgb * .93, art, .07 * smoothstep(.3, .8, c.a));      // the picture barely shows through
        col *= mix(.58, 1.0, up);
        col += .20 * exp(-pow((a - 2.25) / .30, 2.0));
    } else {
        col = mix(paper.rgb, art, smoothstep(.30, .80, c.a));
        col *= 1.0 - .10 * clamp(1.0 - sd / 1.5, 0.0, 1.0) * step(.5, border);   // the cut edge of the vinyl
        col *= 1.0 - .42 * sin(a);
        col += .16 * exp(-pow((a - .55) / .22, 2.0)) * step(.001, a);
    }
    col = slope > 0.0 ? mix(col, vec3(1.0), slope * .22) : col * (1.0 + slope * .34);
    float band = uv.x * .8 + uv.y * .6 - gloss * 2.0 + .3;
    col += .26 * clamp(420.0 / max(size.x, size.y), .42, 1.0) * exp(-band * band * 55.0) * step(.001, gloss) * step(gloss, .999);
    fragColor = vec4(clamp(col, 0.0, 1.0) * body, body) * qt_Opacity;
}
