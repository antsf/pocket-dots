#version 440
// The frozen screen: the light does not change. All that is seen of it is a wave that leaves from the pointer.
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix; float qt_Opacity;
    vec2 size; vec2 from; vec2 exit; float wave; float leave; float ring;
};
layout(binding = 1) uniform sampler2D shot;
void main() {
    vec3 c = texture(shot, qt_TexCoord0).rgb;
    vec2 p = qt_TexCoord0 * size;
    float d = distance(p, from), r = wave * (length(size) + 160.0);
    float crest = ring * .26 * exp(-pow((d - r + 40.0) / 30.0, 2.0)) * step(.001, wave) * (1.0 - smoothstep(.60, .95, wave));
    c += (1.0 - c) * crest;
    // leaving: the live screen comes back from the pointer outwards
    float e = distance(qt_TexCoord0 * size, exit), q = leave * (length(size) + 160.0), keep = 1.0;
    if (leave > 0.0) {
        keep = smoothstep(q - 46.0, q, e);
        c += (1.0 - c) * ring * .22 * exp(-pow((e - q - 14.0) / 22.0, 2.0)) * (1.0 - smoothstep(.70, 1.0, leave));
    }
    fragColor = vec4(c, 1.0) * keep * qt_Opacity;
}
