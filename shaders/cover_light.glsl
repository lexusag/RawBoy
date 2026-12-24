// The light of Video mode's covers (RawBoy Desktop): the film leaks and lens flares of light_leak.glsl, film_leak.glsl and
// lens_flare.glsl by themselves, to be laid over a clip's graded frame. Both are exposed into the picture as
// 1 - (1 - c) * exp(-E), which is what blending with Screen does with 1 - exp(-E): this pass draws that.
// ios/shaders/gen.sh puts the header, stubs for the develop's grain and those files before this one.
uniform vec4 uCoverAt;   // the clip's picture px at the target's px (0, 0) (xy), and picture px per target px (zw)
uniform vec4 uCoverShow; // how much of it (0..1), a wipe's edge and half its softness (target px), dither (0 none, else a seed)

void main() {
    vec2 p = uCoverAt.xy + gl_FragCoord.xy * uCoverAt.zw;
    vec3 light = lfExpose(flExposeLight(vec3(0.0), p), p);
    if (uCoverShow.w > 0.0) {
        // Wide glows would step in 8 bits.
        float most = max(light.r, max(light.g, light.b));
        light += (leakHash(floor(gl_FragCoord.xy) + uCoverShow.w) - 0.5) / 255.0 * clamp(most * 40.0, 0.0, 1.0);
    }
    float show = uCoverShow.x * (1.0 - smoothstep(uCoverShow.y - uCoverShow.z, uCoverShow.y + uCoverShow.z, gl_FragCoord.x));
    fragColor = vec4(clamp(light, 0.0, 1.0) * show, 1.0);
}
