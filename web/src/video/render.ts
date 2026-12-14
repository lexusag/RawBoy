import type { LutData } from '../engine/lut/LutData';
import VIDEO_DENOISE from '../../../shaders/video_denoise.frag?raw';
import { noiseProfileOf, videoNoiseModel, type VideoDenoiseStrength } from './denoise';
import { warmthMatrix } from './wb';
import { colourOf, colourOf2020, type RbrawFrame, type RbrawHeader } from './rbraw';

/** What the shader should do to the clip. */
export interface VideoGrade {
  /** 0 = original, 1 = a look (display LUT), 2 = a film stock (film LUT then print LUT). */
  mode: 0 | 1 | 2;
  /** How the clip is encoded: 0 Rec.709/sRGB, 1 Apple Log (BT.2020), 2 HLG (BT.2020), 3 a RAW take (linear BT.2020, developed by [VideoRenderer.drawRaw]). */
  input: 0 | 1 | 2 | 3;
  exposureEv: number;
  /** RAW takes only: white balance shift from the as-shot one (Warmth -30..30, + = warmer; Tint, + = more magenta). Omitted = 0. */
  warmth?: number;
  tint?: number;
  /** 1 = unchanged; power of luma/0.18 around middle grey. */
  contrast: number;
  /** 0..1 mix between the original and the graded picture. */
  strength: number;
  grain: number;
  look: LutData | null;
  film: LutData | null;
  print: LutData | null;
  densityMin: number[];
  densityMax: number[];
}

const VERT = `#version 300 es
out vec2 vUv;
void main() {
  vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
  vUv = vec2(p.x, 1.0 - p.y);
  gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}`;

// Apple Log constants and curve as in shaders/film_form.glsl (Apple Log Profile white paper).
const FRAG = `#version 300 es
precision highp float;
precision highp sampler3D;
in vec2 vUv;
out vec4 outColor;
uniform sampler2D uVideo;
uniform sampler3D uLook, uFilm, uPrint;
uniform float uLookSize, uFilmSize, uPrintSize;
uniform int uMode, uInput;
uniform float uContrast, uEv, uStrength, uGrain, uFrame;
uniform vec3 uDMin, uDMax;
uniform vec3 uStab; // stabilisation: picture shift (fractions of the frame) and zoom

const float R0 = -0.05641088, RT = 0.01, C = 47.28711236, B = 0.00964052, G = 0.08550479, BETA = 0.69336945;
vec3 appleLogEncode(vec3 x) {
  vec3 lo = C * (x - R0) * (x - R0);
  vec3 hi = G * log2(max(x, RT) + B) + BETA;
  return mix(mix(vec3(0.0), lo, step(vec3(R0), x)), hi, step(vec3(RT), x));
}
vec3 appleLogDecode(vec3 p) {
  float pt = C * (RT - R0) * (RT - R0);
  vec3 lo = sqrt(max(p, 0.0) / C) + R0;
  vec3 hi = exp2((p - BETA) / G) - B;
  return mix(lo, hi, step(vec3(pt), p));
}
vec3 hlgDecode(vec3 x) {
  const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
  vec3 lo = x * x / 3.0;
  vec3 hi = (exp((x - c) / a) + b) / 12.0;
  return mix(lo, hi, step(vec3(0.5), x)) * 3.75; // 18 % grey (signal ~0.38) lands on 0.18
}
vec3 srgbDecode(vec3 c) { return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c)); }
vec3 srgbEncode(vec3 l) { l = max(l, 0.0); return mix(l * 12.92, 1.055 * pow(l, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), l)); }
const mat3 REC709_TO_2020 = mat3(0.6274, 0.0691, 0.0164, 0.3293, 0.9195, 0.0880, 0.0433, 0.0114, 0.8956);
const mat3 REC2020_TO_709 = mat3(1.6605, -0.1246, -0.0182, -0.5876, 1.1329, -0.1006, -0.0728, -0.0083, 1.1187);
vec3 lut3(sampler3D t, float size, vec3 c) { return texture(t, clamp(c, 0.0, 1.0) * ((size - 1.0) / size) + 0.5 / size).rgb; }
float hash(vec2 p, float s) { vec3 q = fract(vec3(p.xyx) * 0.1031 + s * 0.0137); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }

vec3 shoulder(vec3 lin) { vec3 l = max(REC2020_TO_709 * lin, 0.0); return srgbEncode(l * 1.1 / (1.0 + 0.1 * l)); }

void main() {
  vec3 tex = texture(uVideo, (vUv - 0.5) / uStab.z + 0.5 + uStab.xy).rgb;
  // A RAW take arrives as scene light: its "original" is that light through the same soft shoulder as log and HLG.
  vec3 src = uInput == 3 ? shoulder(tex * exp2(uEv)) : tex;
  if (uMode == 0) { outColor = vec4(src, 1.0); return; }
  // Scene-linear BT.2020, 0.18 = middle grey.
  vec3 lin;
  if (uInput == 3) lin = tex;
  else if (uInput == 1) lin = appleLogDecode(src);
  else if (uInput == 2) lin = hlgDecode(src);
  else lin = REC709_TO_2020 * srgbDecode(src);
  lin *= exp2(uEv);
  lin *= pow(max(dot(lin, vec3(0.2627, 0.6780, 0.0593)), 1e-8) / 0.18, uContrast - 1.0);
  vec3 graded;
  if (uMode == 2) {
    vec3 span = uDMax - uDMin;
    vec3 d = lut3(uFilm, uFilmSize, appleLogEncode(lin)) * span + uDMin;
    graded = lut3(uPrint, uPrintSize, (d - uDMin) / span);
  } else {
    // Display picture for the look: a plain Rec.709 picture is used as it is, log and HLG get a soft shoulder.
    vec3 disp;
    if (uInput == 0) disp = srgbEncode(srgbDecode(src) * exp2(uEv));
    else disp = shoulder(lin);
    graded = lut3(uLook, uLookSize, disp);
  }
  // Grain: luma noise that moves with the frames, strongest in the midtones.
  float luma = dot(graded, vec3(0.2126, 0.7152, 0.0722));
  float n = hash(gl_FragCoord.xy, uFrame) + hash(gl_FragCoord.xy + 17.0, uFrame) - 1.0;
  graded += n * uGrain * 0.12 * (0.35 + 1.3 * luma * (1.0 - luma));
  outColor = vec4(mix(src, clamp(graded, 0.0, 1.0), uStrength), 1.0);
}`;


// Develops one Bayer frame of a RAW take into linear Rec.2020, upright, as RawBoy Video's player does on the phone
// (engine gl/RawViewfinder.kt: FULL_RES_FRAGMENT's 5x5 Malvar-He-Cutler demosaic, or its 2x2 bin; keep in step).
const RAW_FRAG = `#version 300 es
precision highp float;
precision highp int;
precision highp usampler2D;
uniform usampler2D uRaw;
uniform sampler2D uShadingMap;
uniform float uHasShading;
uniform int uRotation;   // clockwise quarter turns from the recorded frame to upright
uniform int uBin;        // 1: 2x2 bin (half size), 0: full-size demosaic
uniform ivec2 uRawSize;
uniform vec2 uOutSize;
uniform ivec4 uColourAt;
uniform vec4 uBlack;
uniform vec4 uRange;
uniform float uExtraBlack;
uniform vec3 uWb;
uniform mat3 uColor;
uniform mat3 uWbShift; // Warmth / Tint, Rec.2020 -> Rec.2020 (identity as shot)
uniform float uScale;
out vec4 fragColor;

float sampleNorm(ivec2 pos) {
  ivec2 p = clamp(pos, ivec2(0), uRawSize - 1);
  int q = (p.y & 1) * 2 + (p.x & 1);
  return (float(texelFetch(uRaw, p, 0).r) - uBlack[q]) * uRange[q] - uExtraBlack;
}

// The decoders' blendClipped (engine cpp/color_math.h, gl/RawViewfinder.kt's BLEND_CLIPPED; keep in step): blown
// highlights go neutral only within 10% of a channel's clip and only where every channel has substantial light, so a
// red sunrise (red at clip, green and blue far below) keeps its colour.
vec3 blendClipped(vec3 c, vec3 clip) {
  clip = max(clip, vec3(1e-6));
  float rMax = max(max(c.r / clip.r, c.g / clip.g), c.b / clip.b);
  float lowest = min(min(clip.r, clip.g), clip.b);
  float rMin = min(min(c.r, c.g), c.b) / lowest;
  float u = clamp((rMax - 0.9) / 0.1, 0.0, 1.0) * clamp((rMin - 0.5) / 0.3, 0.0, 1.0);
  float t = u * u * (3.0 - 2.0 * u);
  if (!(t > 0.0)) return c;
  vec3 k = min(c, vec3(lowest));
  float a0 = 1.7320508 * (c.r - c.g), b0 = 2.0 * c.b - c.r - c.g;
  float a1 = 1.7320508 * (k.r - k.g), b1 = 2.0 * k.b - k.r - k.g;
  float s0 = a0 * a0 + b0 * b0;
  float ratio = s0 > 0.0 ? sqrt((a1 * a1 + b1 * b1) / s0) : 1.0;
  float l = (c.r + c.g + c.b) / 3.0, a = a0 * ratio / 3.0, bb = b0 * ratio / 3.0;
  vec3 blended = vec3(l + 0.8660254 * a - 0.5 * bb, l - 0.8660254 * a - 0.5 * bb, l + bb);
  return mix(c, blended, t);
}

void main() {
  // Row 0 of the target is the picture's top.
  vec2 up = gl_FragCoord.xy / uOutSize;
  float u = up.x, v = up.y;
  vec2 b;
  if (uRotation == 1) b = vec2(v, 1.0 - u);
  else if (uRotation == 2) b = vec2(1.0 - u, 1.0 - v);
  else if (uRotation == 3) b = vec2(1.0 - v, u);
  else b = vec2(u, v);
  vec3 cam = vec3(0.0);
  if (uBin == 1) {
    ivec2 blocks = uRawSize / 2;
    ivec2 p = clamp(ivec2(b * vec2(blocks)), ivec2(0), blocks - 1) * 2;
    vec4 n = vec4(sampleNorm(p), sampleNorm(p + ivec2(1, 0)), sampleNorm(p + ivec2(0, 1)), sampleNorm(p + ivec2(1, 1)));
    vec3 count = vec3(0.0);
    for (int i = 0; i < 4; i++) { cam[uColourAt[i]] += n[i]; count[uColourAt[i]] += 1.0; }
    cam /= max(count, vec3(1.0));
  } else {
    ivec2 p = clamp(ivec2(b * vec2(uRawSize)), ivec2(0), uRawSize - 1);
    int c = uColourAt[(p.y & 1) * 2 + (p.x & 1)];
    float C = sampleNorm(p);
    float N = sampleNorm(p + ivec2(0, -1)), S = sampleNorm(p + ivec2(0, 1));
    float W = sampleNorm(p + ivec2(-1, 0)), E = sampleNorm(p + ivec2(1, 0));
    float NW = sampleNorm(p + ivec2(-1, -1)), NE = sampleNorm(p + ivec2(1, -1));
    float SW = sampleNorm(p + ivec2(-1, 1)), SE = sampleNorm(p + ivec2(1, 1));
    float N2 = sampleNorm(p + ivec2(0, -2)), S2 = sampleNorm(p + ivec2(0, 2));
    float W2 = sampleNorm(p + ivec2(-2, 0)), E2 = sampleNorm(p + ivec2(2, 0));
    if (c == 0 || c == 2) {
      float g = (4.0 * C + 2.0 * (N + S + E + W) - (N2 + S2 + E2 + W2)) * 0.125;
      float opp = (6.0 * C + 2.0 * (NW + NE + SW + SE) - 1.5 * (N2 + S2 + E2 + W2)) * 0.125;
      cam = (c == 0) ? vec3(C, g, opp) : vec3(opp, g, C);
    } else {
      int hCol = uColourAt[(p.y & 1) * 2 + ((p.x + 1) & 1)];
      float horiz = (5.0 * C + 4.0 * (E + W) - (NW + NE + SW + SE + E2 + W2) + 0.5 * (N2 + S2)) * 0.125;
      float vert = (5.0 * C + 4.0 * (N + S) - (NW + NE + SW + SE + N2 + S2) + 0.5 * (E2 + W2)) * 0.125;
      cam = (hCol == 0) ? vec3(horiz, C, vert) : vec3(vert, C, horiz);
    }
    cam = max(cam, vec3(0.0));
  }
  // Each channel clips at 1 here; shading and white balance move the clip with the channel.
  vec3 gain = uWb;
  if (uHasShading > 0.5) {
    vec2 grid = vec2(textureSize(uShadingMap, 0));
    gain *= texture(uShadingMap, (b * (grid - 1.0) + 0.5) / grid).rgb;
  }
  cam = blendClipped(max(cam, vec3(0.0)) * gain, gain);
  fragColor = vec4(uWbShift * (uColor * max(cam, vec3(0.0))) * uScale, 1.0);
}`;

/** RawBoy's base exposure (ShaderParams.BASE_EXPOSURE_EV): after it, linear 0.18 is middle grey, as the grade expects. */
const BASE_EXPOSURE_EV = 0.7;

/** Gain the phone's player gives a raw frame: the base exposure plus the ISP's post-raw boost (100 = 1x, at most 8x). */
export function rawFrameScale(postRawBoost: number): number {
  const boost = Math.min(8, Math.max(1, (postRawBoost || 100) / 100));
  return 2 ** BASE_EXPOSURE_EV * boost;
}

/** Size a RAW take is developed at: upright, full or 2x2-binned (half). */
export function rawOutputSize(h: Pick<RbrawHeader, 'width' | 'height' | 'orientation'>, half: boolean): [number, number] {
  const d = half ? 2 : 1;
  const w = Math.floor(h.width / d), hh = Math.floor(h.height / d);
  return h.orientation % 180 === 0 ? [w, hh] : [hh, w];
}

/** WebGL2 renderer: draws video frames through the grade into its canvas. */
export class VideoRenderer {
  private gl: WebGL2RenderingContext;
  private prog: WebGLProgram;
  private videoTex: WebGLTexture;
  private lutTex: WebGLTexture[] = [];
  private lutIds: (string | null)[] = [null, null, null];
  private uni = new Map<string, WebGLUniformLocation | null>();
  private raw: { prog: WebGLProgram; rawTex: WebGLTexture; shadingTex: WebGLTexture; target: WebGLTexture; fbo: WebGLFramebuffer; size: string; shading: Float32Array | null; uni: Map<string, WebGLUniformLocation | null> } | null = null;
  private dn: { prog: WebGLProgram; tex: [WebGLTexture, WebGLTexture]; size: string; at: number; lastFrame: number; uni: Map<string, WebGLUniformLocation | null> } | null = null;
  /**
   * Denoise for the RAW frames drawn next (shaders/video_denoise.frag), or null for none. Its temporal part uses the
   * frame drawn before when [drawRaw]'s frame number follows it, so set it for a run of consecutive frames (an export).
   */
  denoise: VideoDenoiseStrength | null = null;
  /** Stabilisation for the next draws: the picture is shifted by (x, y) (fractions of the frame) and zoomed in. Off: 0, 0, 1. */
  stab = { x: 0, y: 0, zoom: 1 };
  private compile: (type: number, src: string) => WebGLShader;

  constructor(readonly canvas: HTMLCanvasElement | OffscreenCanvas) {
    const gl = (canvas as HTMLCanvasElement).getContext('webgl2', { antialias: false, preserveDrawingBuffer: true }) as WebGL2RenderingContext | null;
    if (!gl) throw new Error('WebGL2 is not available in this browser.');
    this.gl = gl;
    const compile = (this.compile = (type: number, src: string) => {
      const s = gl.createShader(type)!;
      gl.shaderSource(s, src);
      gl.compileShader(s);
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s) ?? 'shader error');
      return s;
    });
    this.prog = gl.createProgram()!;
    gl.attachShader(this.prog, compile(gl.VERTEX_SHADER, VERT));
    gl.attachShader(this.prog, compile(gl.FRAGMENT_SHADER, FRAG));
    gl.linkProgram(this.prog);
    if (!gl.getProgramParameter(this.prog, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(this.prog) ?? 'link error');
    gl.useProgram(this.prog);
    this.videoTex = gl.createTexture()!;
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, this.videoTex);
    for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]] as const) gl.texParameteri(gl.TEXTURE_2D, k, v);
    for (let i = 0; i < 3; i++) {
      const t = gl.createTexture()!;
      gl.activeTexture(gl.TEXTURE1 + i);
      gl.bindTexture(gl.TEXTURE_3D, t);
      for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_R, gl.CLAMP_TO_EDGE]] as const) gl.texParameteri(gl.TEXTURE_3D, k, v);
      this.lutTex.push(t);
      // A 2^3 identity-less placeholder so every sampler is complete.
      gl.texImage3D(gl.TEXTURE_3D, 0, gl.RGB16F, 2, 2, 2, 0, gl.RGB, gl.FLOAT, new Float32Array(24));
    }
    gl.uniform1i(this.u('uVideo'), 0);
    gl.uniform1i(this.u('uLook'), 1);
    gl.uniform1i(this.u('uFilm'), 2);
    gl.uniform1i(this.u('uPrint'), 3);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
  }

  private u(name: string) {
    if (!this.uni.has(name)) this.uni.set(name, this.gl.getUniformLocation(this.prog, name));
    return this.uni.get(name)!;
  }

  private uploadLut(slot: number, lut: LutData | null) {
    const id = lut ? lut.id : null;
    if (id === this.lutIds[slot]) return;
    this.lutIds[slot] = id;
    if (!lut) return;
    const gl = this.gl;
    gl.activeTexture(gl.TEXTURE1 + slot);
    gl.bindTexture(gl.TEXTURE_3D, this.lutTex[slot]);
    gl.texImage3D(gl.TEXTURE_3D, 0, gl.RGB16F, lut.size, lut.size, lut.size, 0, gl.RGB, gl.FLOAT, lut.data);
  }

  setSize(w: number, h: number) {
    if (this.canvas.width !== w || this.canvas.height !== h) {
      this.canvas.width = w;
      this.canvas.height = h;
    }
  }

  /** Draws [source] (a video element or a decoded VideoFrame, [width] x [height] px) through the grade. */
  draw(source: TexImageSource, width: number, height: number, g: VideoGrade, frame: number) {
    const gl = this.gl;
    if (width === 0) return;
    this.setSize(width, height);
    gl.viewport(0, 0, this.canvas.width, this.canvas.height);
    this.uploadLut(0, g.look);
    this.uploadLut(1, g.film);
    this.uploadLut(2, g.print);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, this.videoTex);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, source);
    this.grade(g, frame);
  }

  /** Develops a RAW take's frame ([half]: 2x2 binned) into linear light, then draws it through the grade (input 3). */
  drawRaw(f: RbrawFrame, h: RbrawHeader, half: boolean, g: VideoGrade, frame: number) {
    const gl = this.gl;
    const [w, hh] = rawOutputSize(h, half);
    const r = this.rawPass();
    gl.useProgram(r.prog);
    const u = (n: string) => {
      if (!r.uni.has(n)) r.uni.set(n, gl.getUniformLocation(r.prog, n));
      return r.uni.get(n)!;
    };
    gl.activeTexture(gl.TEXTURE4);
    gl.bindTexture(gl.TEXTURE_2D, r.rawTex);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.R16UI, h.width, h.height, 0, gl.RED_INTEGER, gl.UNSIGNED_SHORT, f.raw);
    gl.activeTexture(gl.TEXTURE5);
    gl.bindTexture(gl.TEXTURE_2D, r.shadingTex);
    if (f.shading && f.shading.data !== r.shading) {
      r.shading = f.shading.data;
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16F, f.shading.cols, f.shading.rows, 0, gl.RGBA, gl.FLOAT, f.shading.data);
    }
    gl.uniform1i(u('uRaw'), 4);
    gl.uniform1i(u('uShadingMap'), 5);
    gl.uniform1f(u('uHasShading'), f.shading ? 1 : 0);
    gl.uniform1i(u('uRotation'), (h.orientation / 90) % 4);
    gl.uniform1i(u('uBin'), half ? 1 : 0);
    gl.uniform2i(u('uRawSize'), h.width, h.height);
    gl.uniform2f(u('uOutSize'), w, hh);
    gl.uniform4iv(u('uColourAt'), colourOf(h.cfa));
    gl.uniform4fv(u('uBlack'), f.meta.blackLevel);
    gl.uniform4fv(u('uRange'), f.meta.blackLevel.map((b) => 1 / Math.max(1, h.whiteLevel - b)));
    gl.uniform1f(u('uExtraBlack'), h.extraBlack);
    const { wb, toRec2020 } = colourOf2020(h, f.meta.asShotNeutral);
    gl.uniform3fv(u('uWb'), wb);
    gl.uniformMatrix3fv(u('uColor'), true, toRec2020);
    gl.uniformMatrix3fv(u('uWbShift'), true, warmthMatrix(g.warmth ?? 0, g.tint ?? 0));
    gl.uniform1f(u('uScale'), rawFrameScale(f.meta.postRawBoost));
    const size = `${w}x${hh}`;
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, r.target);
    if (r.size !== size) {
      r.size = size;
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16F, w, hh, 0, gl.RGBA, gl.HALF_FLOAT, null);
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, r.fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, r.target, 0);
    gl.viewport(0, 0, w, hh);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    let developed = r.target;
    if (this.denoise) {
      const [s, o] = noiseProfileOf(f.meta.noiseProfile, f.meta.iso);
      const model = videoNoiseModel(s, o, wb, toRec2020, rawFrameScale(f.meta.postRawBoost), half);
      developed = this.denoisePass(r.target, w, hh, model, this.denoise, frame);
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.useProgram(this.prog);
    this.setSize(w, hh);
    gl.viewport(0, 0, w, hh);
    this.uploadLut(0, g.look);
    this.uploadLut(1, g.film);
    this.uploadLut(2, g.print);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, developed);
    this.grade({ ...g, input: 3 }, frame);
  }

  /** Runs the denoise over [source] (w × h, linear) with the last output as history; returns the texture it wrote. */
  private denoisePass(source: WebGLTexture, w: number, h: number, model: { a: number[]; b: number[] }, strength: VideoDenoiseStrength, frame: number): WebGLTexture {
    const gl = this.gl;
    const d = this.denoiseProgram();
    const size = `${w}x${h}`;
    const fresh = d.size !== size;
    gl.activeTexture(gl.TEXTURE7); // the history's unit: nothing else is left bound to the grade's TEXTURE0
    if (fresh) {
      d.size = size;
      for (const t of d.tex) {
        gl.bindTexture(gl.TEXTURE_2D, t);
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16F, w, h, 0, gl.RGBA, gl.HALF_FLOAT, null);
      }
    }
    const hasPrev = !fresh && frame === d.lastFrame + 1;
    d.lastFrame = frame;
    const out = d.tex[d.at];
    const prev = d.tex[1 - d.at];
    d.at = 1 - d.at;
    const u = (n: string) => {
      if (!d.uni.has(n)) d.uni.set(n, gl.getUniformLocation(d.prog, n));
      return d.uni.get(n)!;
    };
    gl.useProgram(d.prog);
    gl.activeTexture(gl.TEXTURE6);
    gl.bindTexture(gl.TEXTURE_2D, source);
    gl.activeTexture(gl.TEXTURE7);
    gl.bindTexture(gl.TEXTURE_2D, prev);
    gl.uniform1i(u('uCur'), 6);
    gl.uniform1i(u('uPrev'), 7);
    gl.uniform1f(u('uHasPrev'), hasPrev ? 1 : 0);
    gl.uniform3fv(u('uNoiseA'), model.a);
    gl.uniform3fv(u('uNoiseB'), model.b);
    gl.uniform1f(u('uTemporal'), strength.temporal);
    gl.uniform1f(u('uSpatial'), strength.spatial);
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.raw!.fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, out, 0);
    gl.viewport(0, 0, w, h);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    // Unbind both, so neither is a sampler while the other pass renders into it.
    gl.activeTexture(gl.TEXTURE6);
    gl.bindTexture(gl.TEXTURE_2D, null);
    gl.activeTexture(gl.TEXTURE7);
    gl.bindTexture(gl.TEXTURE_2D, null);
    return out;
  }

  private denoiseProgram() {
    if (this.dn) return this.dn;
    const gl = this.gl;
    gl.activeTexture(gl.TEXTURE7);
    const prog = gl.createProgram()!;
    gl.attachShader(prog, this.compile(gl.VERTEX_SHADER, VERT));
    gl.attachShader(prog, this.compile(gl.FRAGMENT_SHADER, VIDEO_DENOISE));
    gl.linkProgram(prog);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(prog) ?? 'link error');
    const tex = () => {
      const t = gl.createTexture()!;
      gl.bindTexture(gl.TEXTURE_2D, t);
      for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]] as const) gl.texParameteri(gl.TEXTURE_2D, k, v);
      return t;
    };
    this.dn = { prog, tex: [tex(), tex()], size: '', at: 0, lastFrame: -2, uni: new Map() };
    return this.dn;
  }

  private rawPass() {
    if (this.raw) return this.raw;
    const gl = this.gl;
    if (!gl.getExtension('EXT_color_buffer_float')) throw new Error('This browser cannot develop RAW takes (no float render targets in WebGL2).');
    const prog = gl.createProgram()!;
    gl.attachShader(prog, this.compile(gl.VERTEX_SHADER, VERT));
    gl.attachShader(prog, this.compile(gl.FRAGMENT_SHADER, RAW_FRAG));
    gl.linkProgram(prog);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(prog) ?? 'link error');
    const tex = (filter: number) => {
      const t = gl.createTexture()!;
      gl.bindTexture(gl.TEXTURE_2D, t);
      for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, filter], [gl.TEXTURE_MAG_FILTER, filter], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]] as const) gl.texParameteri(gl.TEXTURE_2D, k, v);
      return t;
    };
    gl.activeTexture(gl.TEXTURE4);
    const rawTex = tex(gl.NEAREST);
    gl.activeTexture(gl.TEXTURE5);
    const shadingTex = tex(gl.LINEAR);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16F, 1, 1, 0, gl.RGBA, gl.FLOAT, new Float32Array([1, 1, 1, 1]));
    gl.activeTexture(gl.TEXTURE0);
    const target = tex(gl.LINEAR);
    this.raw = { prog, rawTex, shadingTex, target, fbo: gl.createFramebuffer()!, size: '', shading: null, uni: new Map() };
    return this.raw;
  }

  private grade(g: VideoGrade, frame: number) {
    const gl = this.gl;
    gl.uniform1i(this.u('uMode'), g.mode);
    gl.uniform1i(this.u('uInput'), g.input);
    gl.uniform1f(this.u('uEv'), g.exposureEv);
    gl.uniform1f(this.u('uStrength'), g.strength);
    gl.uniform1f(this.u('uGrain'), g.grain);
    gl.uniform1f(this.u('uContrast'), g.contrast);
    gl.uniform1f(this.u('uFrame'), frame % 4096);
    gl.uniform1f(this.u('uLookSize'), g.look?.size ?? 2);
    gl.uniform1f(this.u('uFilmSize'), g.film?.size ?? 2);
    gl.uniform1f(this.u('uPrintSize'), g.print?.size ?? 2);
    gl.uniform3f(this.u('uStab'), this.stab.x, this.stab.y, this.stab.zoom);
    gl.uniform3fv(this.u('uDMin'), g.densityMin);
    gl.uniform3fv(this.u('uDMax'), g.densityMax);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }
}
