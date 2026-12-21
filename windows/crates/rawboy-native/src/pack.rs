use std::ffi::{c_int, c_void};
use std::path::Path;
use std::sync::atomic::{AtomicI32, Ordering};
use std::sync::Arc;

use crate::engine::{no_unwind, on_big_stack, Engine, NewFile};
use crate::error::{text, Error, Message, Result};
use crate::sys::pack as sys;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PackMode {
    LosslessJpeg,
    LosslessJxl,
    /// Lossy JPEG XL at full size.
    SmallRaw,
    /// Lossy JPEG XL, scaled down.
    Micro,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PackOptions {
    pub mode: PackMode,
    /// JPEG XL distance for the lossy modes (0 = lossless, larger = smaller files).
    pub distance: f32,
    /// JPEG XL effort, 1..9.
    pub effort: i32,
    /// Longest side of [`PackMode::Micro`], in pixels.
    pub max_size: i32,
    /// Longest side of the embedded preview, in pixels; 0 = none.
    pub preview_size: i32,
    pub lens_corrections: bool,
    pub keep_gps: bool,
    pub threads: usize,
}

/// What a file is and, after packing, what was written.
#[derive(Debug, Clone, PartialEq)]
pub struct PackInfo {
    pub make: String,
    pub model: String,
    pub lens: String,
    pub format: String,
    pub width: usize,
    pub height: usize,
    pub dng: bool,
    pub mosaic: bool,
    pub bayer: bool,
    /// Whose lens data the file has: "Sony", "Fujifilm" or empty.
    pub lens_data: String,
    pub lens_distortion: bool,
    pub lens_vignetting: bool,
    pub lens_ca: bool,
    pub adobe_hints: bool,
    pub bits: i32,
    pub compression: String,
    pub dng_version: String,
    // After packing only:
    pub mode_used: PackMode,
    pub linear: bool,
    pub lens_written: bool,
    /// "camera", "rendered" or "none"
    pub preview: String,
    pub out_width: usize,
    pub out_height: usize,
    pub seconds: f64,
}

/// Stops a pack from another thread, within a fraction of a second. Clones share the switch.
#[derive(Debug, Clone, Default)]
pub struct CancelToken(Arc<AtomicI32>);

impl CancelToken {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn cancel(&self) {
        self.0.store(1, Ordering::Relaxed);
    }

    pub fn is_cancelled(&self) -> bool {
        self.0.load(Ordering::Relaxed) != 0
    }
}

type Progress<'a> = &'a (dyn Fn(f64) + Sync);

unsafe extern "C" fn report(fraction: f64, context: *mut c_void) {
    // SAFETY: `pack_to_file` passes a pointer to its `Progress`, which outlives the call.
    let progress = unsafe { *context.cast::<Progress<'_>>() };
    no_unwind(|| progress(fraction));
}

impl Engine {
    fn pack_api(&self) -> Result<&'static sys::PackApi> {
        self.api
            .pack
            .as_ref()
            .ok_or_else(|| Error::Engine("this build can't pack: no Adobe DNG SDK".into()))
    }

    /// What a raw or DNG is, without decoding the picture.
    pub fn inspect_for_packing(&self, bytes: &[u8]) -> Result<PackInfo> {
        let api = self.pack_api()?;
        on_big_stack(move || {
            // SAFETY: a C struct of numbers and characters.
            let mut info: sys::RBPackInfo = unsafe { std::mem::zeroed() };
            let mut message = Message::new();
            let ok = unsafe {
                (api.rb_pack_inspect)(
                    bytes.as_ptr(),
                    bytes.len(),
                    &mut info,
                    message.ptr(),
                    message.len(),
                )
            };
            ok.then(|| PackInfo::from(&info))
                .ok_or_else(|| message.into_error())
        })
    }

    /// Packs a raw or DNG into a DNG at [path], which must not exist yet; a failed or cancelled pack leaves nothing
    /// there. [progress] gets 0..1, from any thread.
    pub fn pack_to_file(
        &self,
        bytes: &[u8],
        path: &Path,
        options: &PackOptions,
        cancel: &CancelToken,
        progress: Progress<'_>,
    ) -> Result<PackInfo> {
        let api = self.pack_api()?;
        let jpeg = &self.api.jpeg;
        let threads = c_int::try_from(options.threads.max(1)).unwrap_or(c_int::MAX);
        let (file, utf8) = NewFile::create(path)?;
        let info = on_big_stack(move || {
            let native = sys::RBPackOptions {
                mode: options.mode.code(),
                distance: options.distance,
                effort: options.effort,
                maxSize: options.max_size,
                previewSize: options.preview_size,
                lensCorrections: options.lens_corrections,
                keepGps: options.keep_gps,
                threads,
                cancel: cancel.0.as_ptr(),
                progress: Some(report),
                progressContext: (&raw const progress).cast_mut().cast(),
            };
            // SAFETY: a C struct of numbers and characters.
            let mut info: sys::RBPackInfo = unsafe { std::mem::zeroed() };
            let mut message = Message::new();
            let ok = unsafe {
                (api.rb_pack_to_file)(
                    bytes.as_ptr(),
                    bytes.len(),
                    &native,
                    // C to C: the preview is allocated and freed by the DLLs' own C runtime.
                    Some(jpeg.rb_jpeg_encode_preview),
                    std::ptr::null_mut(),
                    utf8.as_ptr(),
                    &mut info,
                    message.ptr(),
                    message.len(),
                )
            };
            ok.then(|| PackInfo::from(&info))
                .ok_or_else(|| message.into_error())
        })?;
        file.keep();
        Ok(info)
    }
}

impl PackMode {
    // An enum's type differs per C compiler: unsigned here, int with MSVC, where the cast does nothing.
    #[allow(clippy::unnecessary_cast)]
    fn code(self) -> c_int {
        (match self {
            PackMode::LosslessJpeg => sys::RBPackMode_RB_PACK_LOSSLESS_JPEG,
            PackMode::LosslessJxl => sys::RBPackMode_RB_PACK_LOSSLESS_JXL,
            PackMode::SmallRaw => sys::RBPackMode_RB_PACK_SMALL_RAW,
            PackMode::Micro => sys::RBPackMode_RB_PACK_MICRO,
        }) as c_int
    }

    fn from_code(code: c_int) -> PackMode {
        [PackMode::LosslessJxl, PackMode::SmallRaw, PackMode::Micro]
            .into_iter()
            .find(|m| m.code() == code)
            .unwrap_or(PackMode::LosslessJpeg)
    }
}

impl From<&sys::RBPackInfo> for PackInfo {
    fn from(c: &sys::RBPackInfo) -> Self {
        PackInfo {
            make: text(&c.make),
            model: text(&c.model),
            lens: text(&c.lens),
            format: text(&c.format),
            width: c.width as usize,
            height: c.height as usize,
            dng: c.dng,
            mosaic: c.mosaic,
            bayer: c.bayer,
            lens_data: text(&c.lensData),
            lens_distortion: c.lensDistortion,
            lens_vignetting: c.lensVignetting,
            lens_ca: c.lensCa,
            adobe_hints: c.adobeHints,
            bits: c.bits,
            compression: text(&c.compression),
            dng_version: text(&c.dngVersion),
            mode_used: PackMode::from_code(c.modeUsed),
            linear: c.linear,
            lens_written: c.lensWritten,
            preview: text(&c.preview),
            out_width: c.outWidth as usize,
            out_height: c.outHeight as usize,
            seconds: c.seconds,
        }
    }
}
