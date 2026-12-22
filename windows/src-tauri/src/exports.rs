//! Files the native engine writes for the page: exports, whose rows the page sends as it develops them (`NativeImages.ts`), and
//! packed raws (`NativePacker.ts`). Each is written under a temporary name in its folder and only takes its own name when it is
//! whole; nothing is overwritten.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::time::SystemTime;

use rawboy_host::{ErrorCode, HostError, HostPath, Result, SharedBytes, SharedRef};
use rawboy_native::{
    CancelToken, Downscaler, JpegWriter, PackInfo, PackMode, PackOptions, TiffWriter,
};
use serde::{Deserialize, Serialize};
use tauri::ipc::Request;
use tauri::{command, State, Webview};

use crate::photos::{blocking, body, failed, loaded};

/// What the page is having written, by number. One request at a time works on each.
#[derive(Default)]
pub struct Exports {
    last: AtomicU32,
    files: Mutex<HashMap<u32, Arc<Mutex<Writing>>>>,
    downscalers: Mutex<HashMap<u32, Arc<Mutex<Downscaler>>>>,
}

impl Exports {
    /// For a page that is gone. The unfinished files go too.
    pub fn clear(&self) {
        self.files.lock().unwrap().clear();
        self.downscalers.lock().unwrap().clear();
    }

    /// Before the app ends: nothing is dropped then. Waits for a band that is being written.
    pub fn remove_unfinished(&self) {
        for writing in self.files.lock().unwrap().values() {
            if let Ok(mut writing) = writing.lock() {
                writing.writer = None;
                let _ = std::fs::remove_file(writing.temporary.path());
            }
        }
    }

    fn number(&self) -> u32 {
        self.last.fetch_add(1, Ordering::Relaxed) + 1
    }

    fn begin(&self, writing: Writing) -> u32 {
        let file = self.number();
        let writing = Arc::new(Mutex::new(writing));
        self.files.lock().unwrap().insert(file, writing);
        file
    }

    fn file(&self, file: u32) -> Result<Arc<Mutex<Writing>>> {
        let files = self.files.lock().unwrap();
        files.get(&file).cloned().ok_or_else(|| gone("file"))
    }

    fn downscaler(&self, id: u32) -> Result<Arc<Mutex<Downscaler>>> {
        let all = self.downscalers.lock().unwrap();
        all.get(&id).cloned().ok_or_else(|| gone("downscaler"))
    }
}

fn gone(what: &str) -> HostError {
    HostError::new(ErrorCode::Invalid, format!("no such {what}"))
}

/// A file that isn't the user's yet. The writer comes first: it has to close the file before that can be removed.
struct Writing {
    writer: Option<Writer>,
    temporary: Temporary,
}

enum Writer {
    Jpeg(JpegWriter),
    Tiff(TiffWriter),
}

/// A whole file under its temporary name, removed unless it has been moved away.
struct Temporary(HostPath);

impl Temporary {
    /// A name nobody has in [folder]. The dot and `.tmp` keep it out of the Browser and of sync clients, as `rawboy-host`'s own.
    fn new(folder: &str) -> Result<Self> {
        static LAST: AtomicU32 = AtomicU32::new(0);
        let time = SystemTime::UNIX_EPOCH
            .elapsed()
            .map_or(0, |t| t.as_nanos() as u64);
        let name = format!(
            r".rawboy-{:x}-{time:x}-{:x}.tmp",
            std::process::id(),
            LAST.fetch_add(1, Ordering::Relaxed)
        );
        HostPath::parse(&format!(r"{folder}\{name}")).map(Self)
    }

    /// For the engine: with the prefix that lets a path be longer than 260 characters.
    fn path(&self) -> PathBuf {
        let path = self.0.to_string();
        match path.strip_prefix(r"\\") {
            Some(share) => format!(r"\\?\UNC\{share}"),
            None => format!(r"\\?\{path}"),
        }
        .into()
    }
}

impl Drop for Temporary {
    fn drop(&mut self) {
        // Not there if it was moved, or if its writer has removed it.
        let _ = std::fs::remove_file(self.path());
    }
}

#[derive(Deserialize)]
struct Jpeg {
    folder: String,
    width: usize,
    height: usize,
    quality: u8,
}

/// Starts a JPEG in a folder. The body is its EXIF ("Exif\0\0" and a TIFF block), or empty.
#[command]
pub async fn begin_jpeg(exports: State<'_, Exports>, request: Request<'_>) -> Result<u32> {
    let (jpeg, exif) = body::<Jpeg>(&request)?;
    let exif = exif.to_vec();
    let writing = blocking(move || {
        let temporary = Temporary::new(&jpeg.folder)?;
        let mut writer = loaded()?
            .jpeg_writer(&temporary.path(), jpeg.width, jpeg.height, jpeg.quality)
            .map_err(failed)?;
        if !exif.is_empty() {
            writer.write_exif(&exif).map_err(failed)?;
        }
        Ok(Writing {
            writer: Some(Writer::Jpeg(writer)),
            temporary,
        })
    })
    .await?;
    Ok(exports.begin(writing))
}

/// Starts a TIFF in [folder], leaving [header_length] bytes free for what [`finish_image`] gets.
#[command]
pub async fn begin_tiff(
    exports: State<'_, Exports>,
    folder: String,
    width: usize,
    height: usize,
    bits: u8,
    rows_per_strip: usize,
    header_length: usize,
) -> Result<u32> {
    let writing = blocking(move || {
        let temporary = Temporary::new(&folder)?;
        let path = temporary.path();
        let size = (width, height);
        let writer =
            TiffWriter::create(&path, size, bits, rows_per_strip, header_length).map_err(failed)?;
        Ok(Writing {
            writer: Some(Writer::Tiff(writer)),
            temporary,
        })
    })
    .await?;
    Ok(exports.begin(writing))
}

#[derive(Deserialize)]
struct Whose {
    file: u32,
}

/// Appends the rows of 16-bit RGB in the body. Returns the sizes of the TIFF strips written with them.
#[command]
pub async fn write_rows(exports: State<'_, Exports>, request: Request<'_>) -> Result<Vec<u32>> {
    let (Whose { file }, rows) = body(&request)?;
    let rows = samples(rows)?;
    let writing = exports.file(file)?;
    blocking(move || match &mut writing.lock().unwrap().writer {
        Some(Writer::Jpeg(jpeg)) => jpeg.write_rows(&rows).map(|()| Vec::new()).map_err(failed),
        Some(Writer::Tiff(tiff)) => tiff.write_rows(&rows).map_err(failed),
        None => Err(gone("unfinished file")),
    })
    .await
}

fn samples(bytes: &[u8]) -> Result<Vec<u16>> {
    let (samples, []) = bytes.as_chunks() else {
        return Err(HostError::new(ErrorCode::Invalid, "not 16-bit samples"));
    };
    Ok(samples.iter().map(|b| u16::from_le_bytes(*b)).collect())
}

/// Completes the file, a TIFF with the header in the body. It still needs its name: [`keep_file`].
#[command]
pub async fn finish_image(exports: State<'_, Exports>, request: Request<'_>) -> Result<()> {
    let (Whose { file }, header) = body(&request)?;
    let header = header.to_vec();
    let writing = exports.file(file)?;
    blocking(move || match writing.lock().unwrap().writer.take() {
        Some(Writer::Jpeg(jpeg)) => jpeg.finish().map_err(failed),
        Some(Writer::Tiff(tiff)) => tiff.finish(&header).map_err(failed),
        None => Err(gone("unfinished file")),
    })
    .await
}

/// Gives a finished file the name [path]; false when something has that name already.
#[command]
pub async fn keep_file(exports: State<'_, Exports>, file: u32, path: String) -> Result<bool> {
    let writing = exports.file(file)?;
    let kept = blocking(move || {
        let writing = writing.lock().unwrap();
        if writing.writer.is_some() {
            return Err(HostError::new(
                ErrorCode::Invalid,
                "the file isn't finished",
            ));
        }
        match rawboy_host::move_to(&writing.temporary.0, &HostPath::parse(&path)?, false) {
            Ok(()) => Ok(true),
            Err(e) if e.code == ErrorCode::Exists => Ok(false),
            Err(e) => Err(e),
        }
    })
    .await?;
    if kept {
        exports.files.lock().unwrap().remove(&file);
    }
    Ok(kept)
}

/// Removes a file that isn't kept, finished or not.
#[command]
pub async fn drop_file(exports: State<'_, Exports>, file: u32) -> Result<()> {
    let writing = exports.files.lock().unwrap().remove(&file);
    blocking(move || {
        drop(writing);
        Ok(())
    })
    .await
}

/// Starts shrinking a picture that comes in bands: `downscalerCreate` in `protocol.ts`.
#[command]
pub async fn downscaler(
    exports: State<'_, Exports>,
    from: (usize, usize),
    to: (usize, usize),
) -> Result<u32> {
    let downscaler = blocking(move || loaded()?.downscaler(from, to).map_err(failed)).await?;
    let id = exports.number();
    let downscaler = Arc::new(Mutex::new(downscaler));
    exports.downscalers.lock().unwrap().insert(id, downscaler);
    Ok(id)
}

#[derive(Deserialize)]
struct Which {
    id: u32,
}

/// Adds the rows in the body; returns the smaller picture's rows that are finished with them.
#[command]
pub async fn downscaler_push(
    webview: Webview,
    exports: State<'_, Exports>,
    request: Request<'_>,
) -> Result<Option<SharedRef>> {
    let (Which { id }, rows) = body(&request)?;
    let rows = samples(rows)?;
    let downscaler = exports.downscaler(id)?;
    blocking(move || {
        let out = downscaler.lock().unwrap().push(&rows).map_err(failed)?;
        share(&webview, &out)
    })
    .await
}

/// The smaller picture's last rows.
#[command]
pub async fn downscaler_finish(
    webview: Webview,
    exports: State<'_, Exports>,
    id: u32,
) -> Result<Option<SharedRef>> {
    let downscaler = exports.downscalers.lock().unwrap().remove(&id);
    let downscaler = downscaler
        .and_then(Arc::into_inner)
        .ok_or_else(|| gone("downscaler"))?;
    blocking(move || {
        let out = downscaler.into_inner().unwrap().finish().map_err(failed)?;
        share(&webview, &out)
    })
    .await
}

#[command]
pub fn downscaler_drop(exports: State<'_, Exports>, id: u32) {
    exports.downscalers.lock().unwrap().remove(&id);
}

fn share(webview: &Webview, samples: &[u16]) -> Result<Option<SharedRef>> {
    if samples.is_empty() {
        return Ok(None);
    }
    let mut shared = SharedBytes::new(webview, size_of_val(samples))?;
    shared.u16s_mut().copy_from_slice(samples);
    shared.post().map(Some)
}

/// `PackOptions` in web/src/packer/protocol.ts.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Options {
    mode: Mode,
    distance: f32,
    effort: i32,
    max_size: i32,
    preview_size: i32,
    lens_corrections: bool,
    keep_gps: bool,
    threads: usize,
}

#[derive(Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
enum Mode {
    Small,
    Micro,
    LosslessJpeg,
    LosslessJxl,
}

/// `PackInfo` in web/src/packer/protocol.ts.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Info {
    make: String,
    model: String,
    lens: String,
    format: String,
    width: usize,
    height: usize,
    dng: bool,
    mosaic: bool,
    bayer: bool,
    lens_data: String,
    lens_distortion: bool,
    lens_vignetting: bool,
    lens_ca: bool,
    adobe_hints: bool,
    bits: i32,
    compression: String,
    dng_version: String,
    mode_used: Mode,
    linear: bool,
    lens_written: bool,
    preview: String,
    out_width: usize,
    out_height: usize,
    seconds: f64,
}

impl From<PackInfo> for Info {
    fn from(i: PackInfo) -> Self {
        Info {
            make: i.make,
            model: i.model,
            lens: i.lens,
            format: i.format,
            width: i.width,
            height: i.height,
            dng: i.dng,
            mosaic: i.mosaic,
            bayer: i.bayer,
            lens_data: i.lens_data,
            lens_distortion: i.lens_distortion,
            lens_vignetting: i.lens_vignetting,
            lens_ca: i.lens_ca,
            adobe_hints: i.adobe_hints,
            bits: i.bits,
            compression: i.compression,
            dng_version: i.dng_version,
            mode_used: match i.mode_used {
                PackMode::SmallRaw => Mode::Small,
                PackMode::Micro => Mode::Micro,
                PackMode::LosslessJpeg => Mode::LosslessJpeg,
                PackMode::LosslessJxl => Mode::LosslessJxl,
            },
            linear: i.linear,
            lens_written: i.lens_written,
            preview: i.preview,
            out_width: i.out_width,
            out_height: i.out_height,
            seconds: i.seconds,
        }
    }
}

/// What the raw or DNG at [path] is, without decoding the picture.
#[command]
pub async fn inspect_raw(path: String) -> Result<Info> {
    blocking(move || {
        let bytes = rawboy_host::read_file(&HostPath::parse(&path)?)?;
        let info = loaded()?.inspect_for_packing(&bytes).map_err(failed)?;
        Ok(info.into())
    })
    .await
}

#[derive(Serialize)]
pub struct Packed {
    file: u32,
    size: u64,
    info: Info,
}

/// Packs the raw or DNG at [path] into a DNG in [folder], which still needs its name: [`keep_file`].
#[command]
pub async fn pack_raw(
    exports: State<'_, Exports>,
    path: String,
    folder: String,
    options: Options,
) -> Result<Packed> {
    let (temporary, size, info) = blocking(move || {
        let bytes = rawboy_host::read_file(&HostPath::parse(&path)?)?;
        let options = PackOptions {
            mode: match options.mode {
                Mode::Small => PackMode::SmallRaw,
                Mode::Micro => PackMode::Micro,
                Mode::LosslessJpeg => PackMode::LosslessJpeg,
                Mode::LosslessJxl => PackMode::LosslessJxl,
            },
            distance: options.distance,
            effort: options.effort,
            max_size: options.max_size,
            preview_size: options.preview_size,
            lens_corrections: options.lens_corrections,
            keep_gps: options.keep_gps,
            threads: options.threads,
        };
        let temporary = Temporary::new(&folder)?;
        let out = temporary.path();
        let info = loaded()?
            .pack_to_file(&bytes, &out, &options, &CancelToken::new(), &|_| {})
            .map_err(failed)?;
        Ok((temporary, size_of(&out)?, info.into()))
    })
    .await?;
    let file = exports.begin(Writing {
        writer: None,
        temporary,
    });
    Ok(Packed { file, size, info })
}

fn size_of(path: &Path) -> Result<u64> {
    std::fs::metadata(path).map(|m| m.len()).map_err(failed)
}
