//! Files the native engine writes for the page: exports, whose rows the page sends as it develops them (`NativeImages.ts`), and
//! packed raws (`NativePacker.ts`). Each is written under a temporary name in its folder and only takes its own name when it is
//! whole; nothing is overwritten.

use std::collections::{HashMap, HashSet};
use std::fs::{File, FileTimes};
use std::os::windows::fs::FileTimesExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, SystemTime};

use rawboy_host::{ErrorCode, HostError, HostPath, Result, SharedBytes, SharedRef};
use rawboy_native::{
    CancelToken, Downscaler, JpegWriter, PackInfo, PackMode, PackOptions, TiffWriter,
};
use serde::{Deserialize, Serialize};
use tauri::ipc::{Channel, Request};
use tauri::{command, State, Webview};

use crate::photos::{blocking, body, failed, loaded, note};
use crate::rows::{RowMemory, SharedRows};

/// What the page is having written, by number. One request at a time works on each.
#[derive(Default)]
pub struct Exports {
    last: AtomicU32,
    files: Mutex<HashMap<u32, Arc<Mutex<Writing>>>>,
    downscalers: Mutex<HashMap<u32, Arc<Mutex<Downscaler>>>>,
    packs: Packs,
}

impl Exports {
    /// For a page that is gone. The unfinished files go too.
    pub fn clear(&self) {
        self.files.lock().unwrap().clear();
        self.downscalers.lock().unwrap().clear();
        self.packs.stop_all();
    }

    /// Before the app ends: nothing is dropped then. Waits for a band that is being written, and for packs to stop.
    pub fn remove_unfinished(&self) {
        self.packs.stop_all();
        self.packs.wait(Duration::from_secs(5));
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

/// The packs under way, by the ids the page gave them.
#[derive(Default)]
struct Packs {
    ids: Mutex<PackIds>,
    ended: Condvar,
}

#[derive(Default)]
struct PackIds {
    running: HashMap<String, CancelToken>,
    /// Asked to stop while they weren't running: their call is still to come, or they have just ended. Nothing waits for these.
    stopped: HashSet<String>,
}

impl Packs {
    /// Notes the pack [id] until what this returns is dropped.
    fn begin(&self, id: String) -> Packing<'_> {
        let mut ids = self.ids.lock().unwrap();
        let token = CancelToken::new();
        if ids.stopped.remove(&id) {
            token.cancel();
        }
        ids.running.insert(id.clone(), token.clone());
        Packing {
            packs: self,
            id,
            token,
        }
    }

    /// Stops the pack [id], also when its call only arrives after this one.
    fn stop(&self, id: String) {
        let mut ids = self.ids.lock().unwrap();
        match ids.running.get(&id) {
            Some(token) => token.cancel(),
            None => {
                ids.stopped.insert(id);
            }
        }
    }

    fn stop_all(&self) {
        for token in self.ids.lock().unwrap().running.values() {
            token.cancel();
        }
    }

    fn wait(&self, at_most: Duration) {
        let ids = self.ids.lock().unwrap();
        let _ = self
            .ended
            .wait_timeout_while(ids, at_most, |ids| !ids.running.is_empty());
    }
}

struct Packing<'a> {
    packs: &'a Packs,
    id: String,
    token: CancelToken,
}

impl Drop for Packing<'_> {
    fn drop(&mut self) {
        self.packs.ids.lock().unwrap().running.remove(&self.id);
        self.packs.ended.notify_all();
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

    fn path(&self) -> PathBuf {
        long(&self.0)
    }
}

/// [path] for the engine and Rust's own functions: with the prefix that lets it be longer than 260 characters.
fn long(path: &HostPath) -> PathBuf {
    let path = path.to_string();
    match path.strip_prefix(r"\\") {
        Some(share) => format!(r"\\?\UNC\{share}"),
        None => format!(r"\\?\{path}"),
    }
    .into()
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

/// Appends [rows] of 16-bit RGB. Returns the sizes of the TIFF strips written with them.
#[command]
pub async fn write_rows(
    exports: State<'_, Exports>,
    memory: State<'_, RowMemory>,
    file: u32,
    rows: SharedRows,
) -> Result<Vec<u32>> {
    let rows = memory.read(rows)?;
    let writing = exports.file(file)?;
    blocking(move || match &mut writing.lock().unwrap().writer {
        Some(Writer::Jpeg(jpeg)) => jpeg.write_rows(&rows).map(|()| Vec::new()).map_err(failed),
        Some(Writer::Tiff(tiff)) => tiff.write_rows(&rows).map_err(failed),
        None => Err(gone("unfinished file")),
    })
    .await
}

#[derive(Deserialize)]
struct Whose {
    file: u32,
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

/// Adds [rows]; returns the smaller picture's rows that are finished with them.
#[command]
pub async fn downscaler_push(
    webview: Webview,
    exports: State<'_, Exports>,
    memory: State<'_, RowMemory>,
    id: u32,
    rows: SharedRows,
) -> Result<Option<SharedRef>> {
    let rows = memory.read(rows)?;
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

/// Packs the raw or DNG at [path] into a DNG in [folder] with the raw's dates, which still needs its name: [`keep_file`]. Tells
/// [progress] each percent; [`stop_packing`] with the same [id] stops it, and nothing is left.
#[command]
pub async fn pack_raw(
    webview: Webview,
    exports: State<'_, Exports>,
    id: String,
    path: String,
    folder: String,
    options: Options,
    progress: Channel<u32>,
) -> Result<Packed> {
    note(&webview, "Packing", &path);
    let packing = exports.packs.begin(id);
    let cancel = packing.token.clone();
    let (temporary, size, info) = blocking(move || {
        let source = HostPath::parse(&path)?;
        let bytes = rawboy_host::read_file(&source)?;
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
        let told = AtomicU32::new(0);
        let tell = |fraction: f64| {
            let percent = (fraction.clamp(0.0, 1.0) * 100.0) as u32;
            if told.fetch_max(percent, Ordering::Relaxed) < percent {
                let _ = progress.send(percent);
            }
        };
        let info = loaded()?
            .pack_to_file(&bytes, &out, &options, &cancel, &tell)
            .map_err(failed)?;
        // Some drives keep no dates: no reason to lose the DNG.
        let _ = copy_dates(&long(&source), &out);
        Ok((temporary, size_of(&out)?, info.into()))
    })
    .await?;
    let file = exports.begin(Writing {
        writer: None,
        temporary,
    });
    Ok(Packed { file, size, info })
}

/// Stops [`pack_raw`]'s [id].
#[command]
pub fn stop_packing(exports: State<'_, Exports>, id: String) {
    exports.packs.stop(id);
}

/// Gives [to] the dates of [from]: when it was made and when it last changed.
fn copy_dates(from: &Path, to: &Path) -> std::io::Result<()> {
    let from = std::fs::metadata(from)?;
    let times = FileTimes::new()
        .set_modified(from.modified()?)
        .set_created(from.created()?);
    File::options().write(true).open(to)?.set_times(times)
}

fn size_of(path: &Path) -> Result<u64> {
    std::fs::metadata(path).map(|m| m.len()).map_err(failed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_pack_can_be_stopped_before_it_starts() {
        let packs = Packs::default();
        packs.stop("a".into());
        assert!(packs.begin("a".into()).token.is_cancelled());
        // Its end forgets it.
        assert!(!packs.begin("a".into()).token.is_cancelled());
    }

    #[test]
    fn the_end_of_the_app_waits_for_packs_to_stop() {
        let packs = Packs::default();
        packs.wait(Duration::from_secs(60)); // none: at once
        let packing = packs.begin("a".into());
        std::thread::scope(|scope| {
            scope.spawn(move || {
                while !packing.token.is_cancelled() {
                    std::thread::yield_now();
                }
            });
            packs.stop_all();
            packs.wait(Duration::from_secs(60));
        });
        assert!(packs.ids.lock().unwrap().running.is_empty());
    }

    #[test]
    fn a_stop_that_comes_too_late_holds_up_nothing() {
        let packs = Packs::default();
        drop(packs.begin("a".into()));
        packs.stop("a".into());
        let start = std::time::Instant::now();
        packs.wait(Duration::from_secs(60));
        assert!(start.elapsed() < Duration::from_secs(30));
    }

    #[test]
    fn a_copy_gets_its_sources_dates() {
        let folder = std::env::temp_dir().join(format!("rawboy-dates-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let (from, to) = (folder.join("a.raf"), folder.join("a.dng"));
        std::fs::write(&from, "raw").unwrap();
        std::fs::write(&to, "dng").unwrap();
        let day = |n: u64| SystemTime::UNIX_EPOCH + Duration::from_secs(n * 86_400);
        let times = FileTimes::new()
            .set_modified(day(20_000))
            .set_created(day(19_000));
        let file = File::options().write(true).open(&from).unwrap();
        file.set_times(times).unwrap();
        drop(file);
        copy_dates(&from, &to).unwrap();
        let dates = std::fs::metadata(&to).unwrap();
        assert_eq!(dates.modified().unwrap(), day(20_000));
        assert_eq!(dates.created().unwrap(), day(19_000));
        std::fs::remove_dir_all(folder).unwrap();
    }
}
