    // Takes the place of main_body.glsl's //@detail lines in the staged preview's second pass (ios/shaders/gen.sh): the
    // detail pass has written its result for this very output pixel, so it is read back by pixel, unfiltered.
    vec3 x = texelFetch(uDetail, ivec2(gl_FragCoord.xy), 0).rgb;
    vec4 mids = uDetailMids > 0.5 ? texelFetch(uDetailMid, ivec2(gl_FragCoord.xy), 0) : vec4(0.0);
    float lm[MAX_LAYERS];
    for (int i = 0; i < uLayerCount; ++i) lm[i] = layerMask(i, srcG);
