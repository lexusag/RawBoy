import { DevelopInputs, DevelopProgram, FullscreenQuad, SampleGeometry, createTexture, uploadHalfRgb } from './GlCommon';
import type { PreviewImage } from './PreviewImage';
import type { ShaderParams } from './ShaderParams';
import { ScanUpscaler } from './ScanUpscaler';
import { WaveletDenoise } from './WaveletDenoise';
import { placementOf, type InputPlacement } from './CensorPass';
import { rect, type PixelRect } from './Zoom';

/** OpenGL's own code for it, which a call can still return before WebGL has noticed. */
const GL_CONTEXT_LOST = 0x507;

/**
 * Develops off screen into a 16-bit integer target and reads the result back (port of gl/OffscreenDeveloper.kt):
 * full-resolution export tiles, and small whole-photo renders (thumbnails).
 */
export class OffscreenDeveloper {
  private readonly gl: WebGL2RenderingContext;
  private readonly program: DevelopProgram;
  private readonly quad: FullscreenQuad;
  private readonly inputs: DevelopInputs;
  private readonly inputTexture: WebGLTexture;
  private readonly outputTexture: WebGLTexture;
  private readonly framebuffer: WebGLFramebuffer;
  private readonly denoiser: WaveletDenoise;
  private readonly scanner: ScanUpscaler;
  private uploads = 0;
  /** The preview [renderPreviewRegion] left in the input texture; any other render replaces it. */
  private regionSource: PreviewImage | null = null;
  private denoisedInput = false;
  private lost = false;
  imageWidth = 1;
  imageHeight = 1;
  /** Smallest grain cell for [render] (see SampleGeometry.minGrainPx). */
  minGrainPx = 1;

  constructor() {
    const canvas = new OffscreenCanvas(1, 1);
    const gl = canvas.getContext('webgl2', { antialias: false });
    if (!gl) throw new Error('WebGL2 is not available in this browser');
    this.gl = gl;
    this.program = new DevelopProgram(gl, true);
    this.quad = new FullscreenQuad(gl);
    this.inputs = new DevelopInputs(gl);
    this.inputTexture = createTexture(gl, gl.LINEAR);
    this.outputTexture = createTexture(gl, gl.NEAREST);
    this.framebuffer = gl.createFramebuffer()!;
    this.denoiser = new WaveletDenoise(gl, this.quad);
    this.scanner = new ScanUpscaler(gl, this.quad);
  }

  get maxTextureSize(): number {
    return this.gl.getParameter(this.gl.MAX_TEXTURE_SIZE) as number;
  }

  /** The system took the WebGL context away (the graphics driver was reset, a frame took too long): only a new developer draws again. */
  get isLost(): boolean {
    return this.lost || this.gl.isContextLost();
  }

  setImageSize(width: number, height: number) {
    this.imageWidth = width;
    this.imageHeight = height;
  }

  /**
   * Develops the full-resolution region [out] from [input] (RGB half floats for [inRect], which must contain every
   * source pixel [out] needs). Returns out.width*out.height RGBA values in 0..65535.
   *
   * [scale] > 1 (film scan export): [out] is in output pixels, [scale] times the photo's; the input is first upscaled by
   * [scale] (ScanUpscaler) and [inRect] must have even edges, so the upscaled grid is whole pixels that line up with the
   * output's (an integer number of output pixels from the photo's origin).
   * [preDenoised]: [input] already went through the wavelet denoise pre-pass (AI denoise), so only the shader is told.
   */
  render(params: ShaderParams, input: Uint16Array, inRect: PixelRect, out: PixelRect, scale = 1, preDenoised = false): Uint16Array | Uint32Array {
    const gl = this.gl;
    this.regionSource = null;
    this.inputs.bind(params);
    gl.bindTexture(gl.TEXTURE_2D, this.inputTexture);
    uploadHalfRgb(gl, inRect.width, inRect.height, input);
    let texture = this.censored(params, this.denoised(params, inRect.width, inRect.height, 1, preDenoised), inRect.width, inRect.height, { x: inRect.x, y: inRect.y, scaleX: 1, scaleY: 1 });
    let texW = inRect.width;
    let texH = inRect.height;
    if (scale > 1) {
      texW = Math.round(inRect.width * scale);
      texH = Math.round(inRect.height * scale);
      if (this.scanner.supported) texture = this.scanner.apply(texture, inRect.width, inRect.height, texW, texH, params.denoise);
      else {
        // No float targets: the develop shader samples the source bilinearly at the finer pitch.
        texW = inRect.width;
        texH = inRect.height;
      }
    }
    const geometry = new SampleGeometry(texW, texH, inRect, out, this.imageWidth, this.imageHeight, this.minGrainPx, scale);
    return this.draw(params, geometry, out.width, out.height, texture);
  }

  /** Develops the whole photo from its downscaled [preview] into a [width] x [height] image, as the fit view does. */
  renderPreview(params: ShaderParams, preview: PreviewImage, width: number, height: number): Uint16Array | Uint32Array {
    const gl = this.gl;
    this.regionSource = null;
    this.inputs.bind(params);
    gl.bindTexture(gl.TEXTURE_2D, this.inputTexture);
    uploadHalfRgb(gl, preview.width, preview.height, preview.pixels);
    const geometry = new SampleGeometry(
      preview.width, preview.height, rect(0, 0, preview.fullWidth, preview.fullHeight),
      rect(0, 0, params.lens.outputWidth, params.lens.outputHeight), preview.fullWidth, preview.fullHeight,
    );
    return this.draw(params, geometry, width, height, this.censored(params, this.denoised(params, preview.width, preview.height, preview.width / preview.fullWidth), preview.width, preview.height, placementOf(preview)));
  }

  /**
   * Develops the part [region] (output pixels: the cropped, lens-corrected picture's) of the photo from its downscaled
   * [preview] into [width] x [height]. Many renders of one preview in a row (the look selector's stripes) upload it once.
   */
  renderPreviewRegion(params: ShaderParams, preview: PreviewImage, region: PixelRect, width: number, height: number): Uint16Array | Uint32Array {
    const gl = this.gl;
    this.inputs.bind(params);
    gl.bindTexture(gl.TEXTURE_2D, this.inputTexture);
    if (this.regionSource !== preview) {
      uploadHalfRgb(gl, preview.width, preview.height, preview.pixels);
      this.regionSource = preview;
    }
    const geometry = new SampleGeometry(
      preview.width, preview.height, rect(0, 0, preview.fullWidth, preview.fullHeight), region, preview.fullWidth, preview.fullHeight,
    );
    return this.draw(params, geometry, width, height, this.censored(params, this.denoised(params, preview.width, preview.height, preview.width / preview.fullWidth), preview.width, preview.height, placementOf(preview)));
  }

  /** [texture] through the censor pre-pass (CensorPass) when censor layers are on. */
  private censored(p: ShaderParams, texture: WebGLTexture, width: number, height: number, at: InputPlacement): WebGLTexture {
    return this.inputs.censor.apply(p.censor, 'export', texture, `u${this.uploads}`, width, height, at);
  }

  /** The input texture, or its copy through the wavelet denoise pre-pass when denoise is on (see WaveletDenoise). */
  private denoised(p: ShaderParams, width: number, height: number, pixelScale: number, preDenoised = false): WebGLTexture {
    this.uploads++; // every render uploads new pixels
    this.denoisedInput = this.denoiser.active(p.denoise, p.colorDenoise);
    if (!this.denoisedInput || preDenoised) return this.inputTexture;
    return this.denoiser.apply(this.inputTexture, `u${this.uploads}`, width, height, pixelScale, p.denoise, p.colorDenoise);
  }

  private draw(params: ShaderParams, geometry: SampleGeometry, width: number, height: number, input: WebGLTexture): Uint16Array | Uint32Array {
    const gl = this.gl;
    gl.bindTexture(gl.TEXTURE_2D, this.outputTexture);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16UI, width, height, 0, gl.RGBA_INTEGER, gl.UNSIGNED_SHORT, null);
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.framebuffer);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, this.outputTexture, 0);
    const status = gl.checkFramebufferStatus(gl.FRAMEBUFFER);
    // What a lost context says, for a while before isContextLost() does.
    this.lost ||= status === gl.FRAMEBUFFER_UNSUPPORTED;
    if (status !== gl.FRAMEBUFFER_COMPLETE) throw new Error(`Framebuffer incomplete: 0x${status.toString(16)}`);

    gl.viewport(0, 0, width, height);
    gl.bindTexture(gl.TEXTURE_2D, input);
    this.program.bind(params, geometry, 1, 1, false); // framebuffer row 0 = output row 0
    this.program.setDenoisePre(this.denoisedInput);
    this.quad.draw();

    // RGBA_INTEGER + UNSIGNED_INT is always readable from an unsigned integer target. Never try UNSIGNED_SHORT,
    // even when IMPLEMENTATION_COLOR_READ_TYPE advertises it: Chrome on Mali (Pixel 9 Pro) rejects it in ANGLE's
    // RGBA16 readPixels workaround, and on Chrome 155 that loses the WebGL context (every canvas on the page).
    let error = gl.getError();
    let out: Uint32Array | null = null;
    if (error === gl.NO_ERROR) {
      out = new Uint32Array(width * height * 4);
      gl.readPixels(0, 0, width, height, gl.RGBA_INTEGER, gl.UNSIGNED_INT, out);
      error = gl.getError();
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    this.lost ||= error === gl.CONTEXT_LOST_WEBGL || error === GL_CONTEXT_LOST;
    if (error !== gl.NO_ERROR || !out) throw new Error(`GL error 0x${error.toString(16)} during develop`);
    return out;
  }

  release() {
    const gl = this.gl;
    gl.deleteFramebuffer(this.framebuffer);
    gl.deleteTexture(this.inputTexture);
    gl.deleteTexture(this.outputTexture);
    this.denoiser.release();
    this.scanner.release();
    this.quad.release();
    this.inputs.release();
    this.program.release();
  }
}
