
// The clipping warning by the look's own white and black (Metal builds, ios/shaders/gen.sh): a film's paper white and deepest
// black are not 255 and 0, and light lost against them is lost all the same. Set by DevelopRenderer from ClipLevels.
uniform vec3 uClipWhite;  // any channel from here on: red
uniform vec3 uClipBlack;  // every channel down to here: blue

vec3 lookClipWarning(vec3 c) {
    if (any(greaterThanEqual(c, uClipWhite))) return vec3(1.0, 0.0, 0.0);
    if (all(lessThanEqual(c, uClipBlack))) return vec3(0.0, 0.35, 1.0);
    return c;
}
