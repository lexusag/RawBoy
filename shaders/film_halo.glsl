// Halation as its own effect (DevelopParams.filmHalo, RawBoy Camera's photo editor): light that went through a film, was reflected
// at the back of its base and came back around where it entered. Assembled after film_form.glsl by the Metal builds only
// (ios/shaders/gen.sh). The film stocks' own small halation (filmOptics) stays as it is and doesn't depend on this.
//
// uHaloMap: the photo's bright light spread as the base returns it, for the whole photo and at this exposure (metal/FilmHalo.swift
// has the optics). A texture without a sampler, as uToneTable.
layout(binding = 22) uniform highp texture2D uHaloMap;
uniform vec4 uFilmHalo; // share of the light that comes back to each layer; w: 1 = one layer (black and white). All 0 = off

// Quadratic B-spline from 9 texels: round and without the map's grid.
vec3 haloAt(vec2 uv) {
    ivec2 size = textureSize(uHaloMap, 0);
    vec2 st = uv * vec2(size) - 0.5;
    vec2 near = floor(st + 0.5);
    vec2 f = st - near;
    vec2 w[3] = vec2[3](0.5 * (0.5 - f) * (0.5 - f), 0.75 - f * f, 0.5 * (0.5 + f) * (0.5 + f));
    vec3 sum = vec3(0.0);
    for (int j = 0; j < 3; ++j) {
        for (int i = 0; i < 3; ++i) {
            ivec2 at = clamp(ivec2(near) + ivec2(i - 1, j - 1), ivec2(0), size - 1);
            sum += w[i].x * w[j].y * texelFetch(uHaloMap, at, 0).rgb;
        }
    }
    return sum;
}

// On scene light, before the exposure, the film and the curves: the film sees this light like any other, so that it turns from
// orange beside a lamp to red further out by itself, as the layers fill up one after the other.
vec3 filmHalo(vec3 x, vec2 imagePx) {
    vec3 back = uFilmHalo.rgb * haloAt(imagePx / uImageSize);
    // The light comes from behind and meets the red layer first; the green one gets what the red let through, and the blue one
    // lies behind a yellow filter. So blue and green lamps, which leave little for the red layer, hardly halate.
    if (uFilmHalo.w < 0.5) back.gb = min(back.gb, back.r * vec2(0.35, 0.05));
    // Where the picture is white already there is nothing to add: a bright sky would only turn pink.
    return x + back * (1.0 - bloomKnee(scatterLight(x), uExposure));
}
