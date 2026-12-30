#!/bin/sh
# Generates the Metal develop shaders from <repo>/shaders (the source of truth, shared with Android and the web).
# The fragment shader is assembled exactly as engine/.../gl/Shaders.kt does (header, develop.glsl, main_body.glsl,
# LUT, curves and output lines), compiled to SPIR-V by glslang (Vulkan "relaxed" rules gather the loose uniforms into one
# block) and translated to MSL by SPIRV-Cross. Outputs, in ios/build/generated/:
#   develop_vert.metal, develop_frag.metal (preview, float out), develop_export.metal (16-bit unsigned out)
#   develop_detail.metal + develop_light.metal (the preview shader in two passes, see StagedDevelop.swift)
#   DevelopLayout.swift: uniform offsets and texture/buffer indices from SPIRV-Cross's reflection
# Needs glslang and spirv-cross (brew install glslang spirv-cross). Run by xcodegen and by a pre-build phase.
set -e
cd "$(dirname "$0")/.."
SRC=../shaders
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

generate() {  # generate <out dir> <temp dir>
OUT=$1
TMP=$2
mkdir -p "$OUT" "$TMP"

header() {  # header <out declaration>
    # GLSL ES 3.10 for SPIR-V (3.00 has no SPIR-V target); everything else as Shaders.kt.
    # texelFetch from uToneTable and uFinishTable (shaders/tone.glsl, finish.glsl), textures without a sampler: the light pass has no sampler left.
    printf '#version 310 es\n#extension GL_EXT_samplerless_texture_functions : require\nprecision highp float;\nprecision highp int;\nprecision highp sampler2D;\nprecision highp sampler3D;\n'
    printf '%s\n' "$1"
    printf '#define RB_WIDE 1\n'  # shaders/wide_color.glsl
    printf '#define MAX_LAYERS 16\n'  # Masks.maxLayers
}

body() {  # develop.glsl, wide_color.glsl, tone.glsl, color_edit.glsl, finish.glsl, clip_look.glsl, the film formation, film_halo.glsl, lens_blur.glsl, light_leak.glsl, film_leak.glsl, lens_flare.glsl, light_fx.glsl, main_body.glsl
    cat "$SRC/develop.glsl"
    cat "$SRC/wide_color.glsl"
    cat "$SRC/tone.glsl"
    cat "$SRC/color_edit.glsl"
    cat "$SRC/finish.glsl"
    cat "$SRC/clip_look.glsl"
    cat "$SRC/film_form.glsl"
    cat "$SRC/film_halo.glsl"
    cat "$SRC/lens_blur.glsl"
    cat "$SRC/light_leak.glsl"
    cat "$SRC/film_leak.glsl"
    cat "$SRC/lens_flare.glsl"
    cat "$SRC/light_fx.glsl"
    cat "$SRC/main_body.glsl"
}

{ header "out vec4 fragColor;"; body
  printf '    if (uLutAmount > 0.0) c = uWide > 0.0 ? wideLut() : clamp(applyLut(c), 0.0, 1.0);\n    if (uColorEdit != vec4(0.0)) c = applyColorEdits(c, lm);\n    if (uCurveOn > 0.0) c = applyCurves(c);\n    if (dot(uToneParts, vec4(1.0)) > 0.0) c = applyTone(c, uToneParts, 0);\n    if (uLayerCount > 0) c = applyLayerTones(c, lm);\n    if (uLeakCount > 0) c = applyLeaks(c, srcG, outPx);\n    if (uFlCount > 0) c = applyFilmLeaks(c, srcG, outPx);\n    if (uLfCount > 0) c = applyFlares(c, srcG, outPx);\n    if (uFxCount > 0) c = applyLightFx(c, srcG, outPx);\n    if (uMonoFx > 0.0) c = monoFx(c);\n    if (dot(abs(uFinishParts), vec4(1.0)) > 0.0) c = applyFinish(c);\n    if (uColorEdit.z > 0.0) c = colorOutside(c);\n    if (uWide > 1.5) c = narrowed(c);\n'
  printf '    float fm = uClipFrame > 0.5 ? frameMask(srcG) : 1.0;\n    if (uMaskView > 0) c = mix(c, uMaskView > MAX_LAYERS ? vec3(0.16, 0.42, 1.0) : vec3(1.0, 0.0, 0.0), 0.5 * lm[(max(uMaskView, 1) - 1) %% MAX_LAYERS]);\n    if (uClipWarn > 0.0 && fm >= 1.0) c = lookClipWarning(c);\n    fragColor = vec4(c * fm, 1.0);\n}\n'
} > "$TMP/develop_whole.frag"

# The preview shader's switches for the viewfinder and the video (LiveShader.swift): Metal function constants that turn the
# uniforms of an effect into constants, so that the compiler leaves the effect out. Each line: uniform, the switch that keeps
# it, its value without. Left alone every switch is on, and the shader is the whole one (Pro, Auto, a photo's preview). The
# export has none. A new effect stays in every version until it has a line here and its reason in LiveShader.needsWhole (or a
# switch of its own): with the line alone the viewfinder would silently drop it.
cat > "$TMP/live.txt" << 'EOF'
uToneMapper        kWhole         0
uDenoise           kWhole         0.0
uDenoiseWide       kWhole         0.0
uDenoisePre        kWhole         0.0
uLiveChroma        kWhole         vec2(0.0)
uSharpen           kSharpen       0.0
uLocalContrast     kWhole         0.0
uRetouch           kWhole         0.0
uSkinFix           kWhole         0.0
uAnamorphic        kWhole         0.0
uBloomPre          kWhole         0.0
uGrainHeld         kWhole         0.0
uCurveOn           kWhole         0.0
uClipWarn          kWhole         0.0
uToneParts         kWhole         vec4(0.0)
uFinishParts       kWhole         vec4(0.0)
uColorEdit         kWhole         vec4(0.0)
uFilmHalo          kWhole         vec4(0.0)
uLayerCount        kWhole         0
uMaskView          kWhole         0
uBokehScale        kWhole         0.0
uDepthBlur         kWhole         vec4(0.0)
uLeakCount         kWhole         0
uFlCount           kWhole         0
uLfCount           kWhole         0
uFxCount           kWhole         0
uFisheyeT          kWhole         0.0
uClipFrame         kWhole         0.0
uFillOutside       kWhole         0.0
uWarpOn            kWarp          0.0
uWarpPlanes        kWarp          1.0
uCaShift           kWhole         vec2(0.0)
uVigOn             kWhole         0.0
uShadingUndo       kWhole         0.0
uDisplaySource     kDisplaySource 0.0
uFilmAmount        kFilm          0.0
uFilmAmount        kToneMapper    1.0
uLutAmount         kLut           0.0
uBloom             kBloom         0.0
uGrain             kGrain         0.0
uColorDenoise      kColorDenoise  0.0
uColorDenoiseWide  kColorDenoise  0.0
uClarity           kClarity       0.0
uHaloPre           kHaloSum       1.0
EOF
python3 -I - "$TMP/live.txt" "$TMP/develop_whole.frag" "$TMP/develop_frag.frag" << 'EOF'
import re, sys
table, source, out = sys.argv[1:]
code = open(source, encoding="utf-8").read()
switches, values = [], {}
for uniform, switch, without in (line.split() for line in open(table)):
    if switch not in switches: switches.append(switch)
    values.setdefault(uniform, []).append((switch, without))
for uniform, cases in values.items():
    value = uniform  # a macro isn't expanded inside itself: this is the uniform
    for switch, without in reversed(cases): value = f"({switch} ? {value} : {without})"
    code, n = re.subn(rf"(?m)^(uniform\s+(?:highp\s+)?\w+\s+{uniform}\s*;.*)$", rf"\1\n#define {uniform} {value}", code)
    if n != 1: sys.exit(f"gen.sh: {uniform} is declared {n} times in the develop shader")
head, body = code.split("\nout vec4 fragColor;\n", 1)
declared = "".join(f"layout(constant_id = {i}) const bool {s} = true;\n" for i, s in enumerate(switches))
open(out, "w", encoding="utf-8").write(f"{head}\nout vec4 fragColor;\n{declared}{body}")
EOF

# The same shader in two passes, for a preview that keeps the first one's result while only light and colour change
# (StagedDevelop.swift): detail = main() up to //@detail-end, light = main() with those lines read from the detail texture.
{ header "layout(location = 0) out vec4 fragColor;"; printf 'layout(location = 1) out vec4 fragMids;\n'; body | sed '/^    \/\/@detail-end/,$d'
  printf '    fragColor = vec4(x, 1.0);\n    fragMids = mids;\n}\n'
} > "$TMP/develop_detail.frag"

{ header "out vec4 fragColor;"; printf 'uniform sampler2D uDetail;\nlayout(binding = 27) uniform highp texture2D uDetailMid;\nuniform float uDetailMids;\n'; body | sed '/^    \/\/@detail-begin/,$d'
  cat "$SRC/light_head.glsl"
  sed '1,/^    \/\/@detail-end/d' "$TMP/develop_whole.frag"
} > "$TMP/develop_light.frag"

{ header "out uvec4 fragColor;"; body
  printf '    if (uLutAmount > 0.0) c = uWide > 0.0 ? wideLut() : clamp(applyLut(c), 0.0, 1.0);\n    if (uColorEdit != vec4(0.0)) c = applyColorEdits(c, lm);\n    if (uCurveOn > 0.0) c = applyCurves(c);\n    if (dot(uToneParts, vec4(1.0)) > 0.0) c = applyTone(c, uToneParts, 0);\n    if (uLayerCount > 0) c = applyLayerTones(c, lm);\n    if (uLeakCount > 0) c = applyLeaks(c, srcG, outPx);\n    if (uFlCount > 0) c = applyFilmLeaks(c, srcG, outPx);\n    if (uLfCount > 0) c = applyFlares(c, srcG, outPx);\n    if (uFxCount > 0) c = applyLightFx(c, srcG, outPx);\n    if (uMonoFx > 0.0) c = monoFx(c);\n    if (dot(abs(uFinishParts), vec4(1.0)) > 0.0) c = applyFinish(c);\n    if (uWide > 1.5) c = narrowed(c);\n'
  # 16-bit unsigned integer target, as Android's export: exact, no float rounding of the output.
  printf '    if (uClipFrame > 0.5) c *= frameMask(srcG);\n    fragColor = uvec4(uvec3(c * 65535.0 + 0.5), 65535u);\n}\n'
} > "$TMP/develop_export.frag"

# The lens blur's mask pass (shaders/bokeh_prep.glsl, after develop.glsl and the film formation: the develop shader's own layerMask).
{ header "out vec4 fragColor;"; cat "$SRC/develop.glsl" "$SRC/wide_color.glsl" "$SRC/film_form.glsl" "$SRC/lens_blur.glsl" "$SRC/bokeh_prep.glsl"; } > "$TMP/bokeh_prep.frag"

# The film scan export's upscale pre-pass (shaders/scan.frag: one complete program, run in six passes).
sed 's/#version 300 es/#version 310 es/' "$SRC/scan.frag" > "$TMP/scan.frag"

# The censor pre-pass (shaders/censor.frag: one complete program) with the leaks' and flares' own code at its lights line, as
# web's CensorPass.ts puts it there, so that it knows where light that hides what is under it is bright.
{ sed '/^\/\/@lights$/,$d; s/#version 300 es/#version 310 es/' "$SRC/censor.frag"
  printf 'const float uGrain = 0.0;\nconst float uGrainSize = 1.0;\nvec3 grainNoise(vec2 p, float tone) { return vec3(0.0); }\n'
  cat "$SRC/light_leak.glsl" "$SRC/film_leak.glsl" "$SRC/lens_flare.glsl"
  sed '1,/^\/\/@lights$/d' "$SRC/censor.frag"
} > "$TMP/censor.frag"

# The light of Video mode's covers (shaders/cover_light.glsl): the leaks and flares by themselves.
{ header "out vec4 fragColor;"
  printf 'const float uGrain = 0.0;\nconst float uGrainSize = 1.0;\nvec3 grainNoise(vec2 p, float tone) { return vec3(0.0); }\n'
  cat "$SRC/light_leak.glsl" "$SRC/film_leak.glsl" "$SRC/lens_flare.glsl" "$SRC/cover_light.glsl"
} > "$TMP/cover_light.frag"

sed 's/#version 300 es/#version 310 es/' "$SRC/develop.vert" > "$TMP/develop_vert.vert"

translate() {  # translate <name> <stage file> <entry point>
    glslangValidator -V -R --aml --amb --quiet -o "$TMP/$1.spv" "$TMP/$2"
    spirv-cross "$TMP/$1.spv" --msl --msl-version 20100 --msl-ios --msl-decoration-binding \
        --rename-entry-point main "$3" "$4" --output "$OUT/$1.metal"
    spirv-cross "$TMP/$1.spv" --reflect --output "$TMP/$1.json"
}
translate develop_vert develop_vert.vert developVertex vert
translate develop_frag develop_frag.frag developFragment frag
translate develop_export develop_export.frag developExportFragment frag
translate develop_detail develop_detail.frag developDetailFragment frag
translate develop_light develop_light.frag developLightFragment frag
translate bokeh_prep bokeh_prep.frag bokehPrepFragment frag
translate scan scan.frag scanFragment frag
translate censor censor.frag censorFragment frag
translate cover_light cover_light.frag coverLightFragment frag

python3 -I - "$TMP" "$OUT/DevelopLayout.swift" << 'EOF'
import json, re, sys
tmp, out = sys.argv[1], sys.argv[2]

def layout(name):
    r = json.load(open(f"{tmp}/{name}.json"))
    ubo = r["ubos"][0]
    members = r["types"][ubo["type"]]["members"]
    uniforms = {m["name"]: (m["offset"], m.get("array_stride", 0), m.get("matrix_stride", 0), m["type"]) for m in members}
    # Only what the pass samples: one it doesn't is still in the reflection, at index 0, over the texture that belongs there.
    used = set(re.findall(r"> (\w+) \[\[texture\(", open(f"{out.rsplit('/', 1)[0]}/{name}.metal").read()))
    textures = {t["name"]: t["binding"] for t in r.get("textures", []) + r.get("separate_images", []) if t["name"] in used}
    # SPIRV-Cross pads the MSL struct to 16 bytes; Metal validation rejects a buffer shorter than the struct.
    return (ubo["block_size"] + 15) // 16 * 16, ubo["binding"], uniforms, textures

switches = [m.groups() for m in re.finditer(r"constant_id = (\d+)\) const bool (\w+)", open(f"{tmp}/develop_frag.frag", encoding="utf-8").read())]

vsize, vbuf, vuni, _ = layout("develop_vert")
fsize, fbuf, funi, ftex = layout("develop_frag")
esize, ebuf, euni, etex = layout("develop_export")
dsize, dbuf, duni, dtex = layout("develop_detail")
lsize, lbuf, luni, ltex = layout("develop_light")
psize, pbuf, puni, ptex = layout("bokeh_prep")
ssize, sbuf, suni, stex = layout("scan")
csize, cbuf, cuni, ctex = layout("censor")
covsize, covbuf, covuni, _ = layout("cover_light")
# Two branches may each add a shader under the same names: git merges that cleanly, and one shader then gets the other's layout.
names = [n for line in re.findall(r"^(\w+(?:, \w+)+) = layout\(", open("shaders/gen.sh").read(), re.M) for n in line.split(", ") if n != "_"]
if len(names) != len(set(names)):
    sys.exit("gen.sh: two layouts share a name: " + ", ".join(sorted({n for n in names if names.count(n) > 1})))
if (fsize, funi, ftex) != (esize, euni, etex):
    sys.exit("gen.sh: preview and export fragment shaders have different layouts")

def table(u):
    return "\n".join(f'        "{n}": .init(offset: {o}, arrayStride: {a}, matrixStride: {m}),  // {t}'
                     for n, (o, a, m, t) in sorted(u.items(), key=lambda kv: kv[1][0]))

swift = f"""// Generated by ios/shaders/gen.sh from <repo>/shaders. Do not edit.

/** Where SPIRV-Cross put the develop shader's uniforms (std140 offsets in the one uniform block) and textures. */
enum DevelopLayout {{
    struct Uniform {{
        let offset: Int
        /** Bytes between array elements, 0 for a single value. */
        let arrayStride: Int
        /** Bytes between matrix columns, 0 for a non-matrix. */
        let matrixStride: Int
    }}

    static let vertexBlockSize = {vsize}
    static let vertexBufferIndex = {vbuf}
    static let vertexUniforms: [String: Uniform] = [
{table(vuni)}
    ]

    static let fragmentBlockSize = {fsize}
    static let fragmentBufferIndex = {fbuf}
    static let fragmentUniforms: [String: Uniform] = [
{table(funi)}
    ]

    /** Texture (and sampler) index of each sampler uniform. */
    static let textures: [String: Int] = [
{chr(10).join(f'        "{n}": {b},' for n, b in sorted(ftex.items(), key=lambda kv: kv[1]))}
    ]

    /** Function constant index of each switch of the preview shader (LiveShader). */
    static let switches: [String: Int] = [
{chr(10).join(f'        "{n}": {i},' for i, n in switches)}
    ]

    /** The staged preview's first pass (main() up to //@detail-end). */
    static let detailBlockSize = {dsize}
    static let detailBufferIndex = {dbuf}
    static let detailUniforms: [String: Uniform] = [
{table(duni)}
    ]
    static let detailTextures: [String: Int] = [
{chr(10).join(f'        "{n}": {b},' for n, b in sorted(dtex.items(), key=lambda kv: kv[1]))}
    ]

    /** The staged preview's second pass: reads the first one's result as uDetail. */
    static let lightBlockSize = {lsize}
    static let lightBufferIndex = {lbuf}
    static let lightUniforms: [String: Uniform] = [
{table(luni)}
    ]
    static let lightTextures: [String: Int] = [
{chr(10).join(f'        "{n}": {b},' for n, b in sorted(ltex.items(), key=lambda kv: kv[1]))}
    ]

    /** The lens blur's mask pass (bokeh_prep.glsl): its own uniform block and textures. */
    static let bokehBlockSize = {psize}
    static let bokehBufferIndex = {pbuf}
    static let bokehUniforms: [String: Uniform] = [
{table(puni)}
    ]
    static let bokehTextures: [String: Int] = [
{chr(10).join(f'        "{n}": {b},' for n, b in sorted(ptex.items(), key=lambda kv: kv[1]))}
    ]

    /** The film scan export's upscale pre-pass (scan.frag). */
    static let scanBlockSize = {ssize}
    static let scanBufferIndex = {sbuf}
    static let scanUniforms: [String: Uniform] = [
{table(suni)}
    ]
    static let scanTextures: [String: Int] = [
{chr(10).join(f'        "{n}": {b},' for n, b in sorted(stex.items(), key=lambda kv: kv[1]))}
    ]

    /** The censor pre-pass (censor.frag). */
    static let censorBlockSize = {csize}
    static let censorBufferIndex = {cbuf}
    static let censorUniforms: [String: Uniform] = [
{table(cuni)}
    ]
    static let censorTextures: [String: Int] = [
{chr(10).join(f'        "{n}": {b},' for n, b in sorted(ctex.items(), key=lambda kv: kv[1]))}
    ]

    /** The light of Video mode's covers (cover_light.glsl). */
    static let coverLightBlockSize = {covsize}
    static let coverLightBufferIndex = {covbuf}
    static let coverLightUniforms: [String: Uniform] = [
{table(covuni)}
    ]
}}
"""
open(out, "w").write(swift)
EOF
}

generate build/generated build/shaders
