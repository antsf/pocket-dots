#version 440
// One thing on the screen, turned into a sticker: two pens run round it and leave the white edge of the vinyl
// behind them. With the pointer on it, it comes up a little. When it is taken, the paper it was stuck on is left.
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix; float qt_Opacity;
    vec4 box; vec2 size; float range; float len; float t; float hot; float gone; float rim; vec4 paper; vec4 under; vec2 screen; vec2 exit; float leave;
    vec4 tuckBox; vec2 tuckSize; vec2 foldDir; float freed; float tucked;
};
layout(binding = 1) uniform sampler2D map;       // R: distance to the outline, G: where along the outline its nearest point is
layout(binding = 2) uniform sampler2D shot;
layout(binding = 3) uniform sampler2D tuck;      // the map of the sheet that is coming off: G, what is behind something else
float sdAt(vec2 uv) { return (texture(map, uv).r - .5) * 2.0 * range; }
void main() {
    vec2 uv = qt_TexCoord0;
    vec4 m = texture(map, uv);
    float sd = (m.r - .5) * 2.0 * range, along = m.g;
    float inside = clamp(sd + .5, 0.0, 1.0);
    float px = 2.0 / max(len, 1.0);                                  // one pixel of the outline, in units of `along`
    float u = clamp((t * (1.0 + 60.0 * px) - along) / (60.0 * px), 0.0, 1.0);      // how long ago the pen went by
    float swell = u * (1.0 + .9 * (1.0 - u) * u * 2.0);              // the edge comes out with a bounce
    float edge = rim * swell * (1.0 + .30 * hot);
    float vinyl = clamp(sd + edge + .5, 0.0, 1.0) * step(.001, u) * m.b;      // (b: 0 where a window is in front)
    vec2 q0 = tuckBox.xy + uv * tuckBox.zw;
    float left = gone * (1.0 - tucked * texture(tuck, q0).g * smoothstep(0.0, 14.0, freed - dot((q0 - .5) * tuckSize, foldDir)));      // a hole only where the sheet has gone from
    float here = 1.0 - left;
    vec4 o = vec4(0.0);

    // its shadow on the paper: the light comes from the top left, as for the stickers in the air
    vec2 throwXY = vec2(1.0 + 3.0 * hot, 2.0 + 6.0 * hot) / size;
    float soft = 3.5 + 8.0 * hot;
    float shade = smoothstep(-soft, soft * .7, sdAt(uv - throwXY) + edge) * (.30 + .10 * hot) * u * m.b;
    float out_ = here * (1.0 - inside);
    o = vec4(0.0, 0.0, 0.0, shade * out_);

    // the edge; and the thing itself, that lights up all at once under the pointer. Once it has all of its edge, it is in front of the edge of whatever is behind it
    o = mix(o, vec4(paper.rgb, 1.0), vinyl * out_);
    vec3 pic = texture(shot, box.xy + uv * box.zw).rgb;
    float whole = t < .999 ? 0.0 : 1.0;
    o += vec4(pic * (whole + .05 * hot * smoothstep(.2, .9, t)), whole) * inside * here;

    if (left > .001) {                                               // the paper underneath, with the thickness of the sheet around it
        vec2 e = vec2(-6.0, -9.0) / size;
        float in_ = clamp(sd + rim + .5, 0.0, 1.0), dark = 1.0 - smoothstep(-1.0, 20.0, sdAt(uv + e) + rim);
        vec3 h = under.rgb * (1.0 - .30 * dark);
        o = mix(o, vec4(h, 1.0), in_ * left);
    }
    if (leave > 0.0) {
        float q = leave * (length(screen) + 160.0);
        o *= smoothstep(q - 46.0, q, distance((box.xy + uv * box.zw) * screen, exit));
    }
    fragColor = o * qt_Opacity;
}
