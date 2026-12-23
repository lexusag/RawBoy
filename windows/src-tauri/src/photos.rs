//! Photos decoded by the native engine (`rawboy_native.dll`) for the page: the commands `NativeDecoder.ts` calls in place of
//! the WebAssembly worker. The decoded photo stays here; the page gets copies of what it draws, in shared memory.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex, OnceLock, RwLock};

use rawboy_host::{ErrorCode, HostError, HostPath, Result, SharedBytes, SharedRef};
use rawboy_native::{Engine, HealStroke, OpenOptions, RawImage, Rect, SkinMask, Spot};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use tauri::ipc::{InvokeBody, Request};
use tauri::plugin::{Builder, TauriPlugin};
use tauri::webview::PageLoadEvent;
use tauri::{command, generate_handler, Manager, RunEvent, State, Webview, Wry};
use windows::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
use windows::Win32::System::Threading::{
    GetCurrentProcess, GetCurrentThread, SetPriorityClass, SetThreadPriority,
    BELOW_NORMAL_PRIORITY_CLASS, THREAD_PRIORITY_HIGHEST,
};

use crate::ai::{self, Ai};
use crate::exports::{self, Exports};
use crate::rows::{self, RowMemory};

pub fn init() -> TauriPlugin<Wry> {
    Builder::new("photos")
        .invoke_handler(generate_handler![
            engine,
            open,
            close,
            downsample,
            copy_tile,
            noise_level,
            detect_blemishes,
            sync_heal,
            decode_jxl,
            exports::begin_jpeg,
            exports::begin_tiff,
            exports::write_rows,
            exports::finish_image,
            exports::keep_file,
            exports::drop_file,
            exports::downscaler,
            exports::downscaler_push,
            exports::downscaler_finish,
            exports::downscaler_drop,
            rows::row_memory,
            rows::drop_row_memory,
            exports::inspect_raw,
            exports::pack_raw,
            exports::stop_packing,
            ai::ai,
            ai::ai_denoise,
            ai::ai_cancel,
            ai::ai_depth,
        ])
        .setup(|app, _| {
            keep_window_first();
            app.manage(Photos::default());
            app.manage(Exports::default());
            app.manage(RowMemory::default());
            app.manage(Ai::default());
            Ok(())
        })
        .on_event(|app, event| {
            if let RunEvent::Exit = event {
                app.state::<Exports>().remove_unfinished();
            }
        })
        .on_page_load(|webview, page| {
            // A page that is gone can't close its photos itself.
            if page.event() == PageLoadEvent::Started {
                webview.state::<Photos>().open.lock().unwrap().clear();
                webview.state::<Exports>().clear();
                webview.state::<RowMemory>().clear();
                webview.state::<Ai>().clear();
            }
        })
        .build()
}

/// Healing writes into a photo while the page may still be asking for its tiles.
type Photo = Arc<RwLock<RawImage>>;

/// The photos the page has open, by number.
#[derive(Default)]
struct Photos {
    last: AtomicU32,
    open: Mutex<HashMap<u32, Photo>>,
}

impl Photos {
    fn get(&self, photo: u32) -> Result<Photo> {
        let open = self.open.lock().unwrap();
        open.get(&photo)
            .cloned()
            .ok_or_else(|| HostError::new(ErrorCode::Invalid, "image closed"))
    }
}

pub fn failed(error: impl std::fmt::Display) -> HostError {
    HostError::new(ErrorCode::Io, error.to_string())
}

pub async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> Result<T> + Send + 'static,
) -> Result<T> {
    tauri::async_runtime::spawn_blocking(work)
        .await
        .unwrap_or_else(|e| Err(failed(e)))
}

/// Remembers for a crash report what is done with the photo at [path]: decoders crash without a word.
pub fn note(webview: &Webview, what: &str, path: &str) {
    let name = path.rsplit(['\\', '/']).next().unwrap_or_default();
    rawboy_shell::note(webview.app_handle(), &format!("{what} {name}"));
}

/// Where the app is, with its DLLs beside it.
pub fn app_folder() -> Result<PathBuf> {
    let app = std::env::current_exe().map_err(failed)?;
    let folder = app
        .parent()
        .ok_or_else(|| failed("the app has no folder"))?;
    Ok(folder.into())
}

/// Decoding takes every core. The app's threads step back for all other programs, the page's processes among them: these
/// are up by the time the page asks for the engine, and keep their own priority.
fn give_way() {
    // SAFETY: the handle is this process's own, and needs no closing.
    let _ = unsafe { SetPriorityClass(GetCurrentProcess(), BELOW_NORMAL_PRIORITY_CLASS) };
}

/// The calling thread, the window's, stays at the others' priority after [`give_way`].
fn keep_window_first() {
    // SAFETY: the handle is this thread's own, and needs no closing.
    let _ = unsafe { SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST) };
}

/// The engine, from the DLLs beside the app.
pub fn loaded() -> Result<Engine> {
    static ENGINE: OnceLock<std::result::Result<Engine, String>> = OnceLock::new();
    let engine = ENGINE.get_or_init(|| {
        let folder = app_folder().map_err(|e| e.to_string())?;
        Engine::load(&folder).map_err(|e| e.to_string())
    });
    engine.clone().map_err(failed)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct EngineInfo {
    dng_sdk: bool,
    /// Bytes of RAM in the machine, 0 when Windows doesn't say.
    memory: u64,
}

fn memory() -> u64 {
    let mut status = MEMORYSTATUSEX {
        dwLength: size_of::<MEMORYSTATUSEX>() as u32,
        ..Default::default()
    };
    // SAFETY: a struct of numbers with its size filled in, as the call wants it.
    match unsafe { GlobalMemoryStatusEx(&mut status) } {
        Ok(()) => status.ullTotalPhys,
        Err(_) => 0,
    }
}

/// Loads the engine. An error means that the page has to decode by itself.
#[command]
async fn engine() -> Result<EngineInfo> {
    blocking(|| {
        let engine = loaded()?;
        give_way();
        Ok(EngineInfo {
            dng_sdk: engine.has_dng_sdk(),
            memory: memory(),
        })
    })
    .await
}

/// `OpenResult` in `protocol.ts`, with null for what is unknown there (NaN): JSON has no such number.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Opened {
    photo: u32,
    width: usize,
    height: usize,
    full_width: usize,
    full_height: usize,
    description: String,
    camera: String,
    // As f64, whose text gives the page the same number the f32 has; its own shortest text wouldn't.
    iso: f64,
    baseline_exposure: Option<f64>,
    clip_level: f64,
    display_referred: bool,
    as_shot_white: [f64; 2],
    lens_name: String,
    lens_info: Vec<f64>,
    lens_shading: Vec<f32>,
    metadata: Metadata,
    depth_map: Option<Depth>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Metadata {
    make: String,
    model: String,
    lens_make: String,
    lens_model: String,
    artist: String,
    copyright: String,
    date_time_original: String,
    sub_sec_time_original: String,
    offset_time_original: String,
    exposure_time: Option<f64>,
    f_number: Option<f64>,
    exposure_bias: Option<f64>,
    focal_length: Option<f64>,
    #[serde(rename = "focalLength35mm")]
    focal_length_35mm: Option<f64>,
    iso: f64,
    gps: Option<Gps>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Gps {
    latitude: [f64; 3],
    longitude: [f64; 3],
    latitude_ref: char,
    longitude_ref: char,
    altitude: Option<f64>,
    below_sea_level: bool,
    time_stamp: Option<[f64; 3]>,
    date_stamp: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Depth {
    width: usize,
    height: usize,
    hardware: bool,
    subject_detected: bool,
    focus_depth: f64,
    data: SharedRef,
    millimetres: Option<SharedRef>,
}

impl Metadata {
    fn of(image: &RawImage) -> Self {
        let m = image.metadata();
        Self {
            make: m.make,
            model: m.model,
            lens_make: m.lens_make,
            lens_model: m.lens_model,
            artist: m.artist,
            copyright: m.copyright,
            date_time_original: m.date_time_original,
            sub_sec_time_original: m.sub_sec_time_original,
            offset_time_original: m.offset_time_original,
            exposure_time: m.exposure_time,
            f_number: m.f_number,
            exposure_bias: m.exposure_bias,
            focal_length: m.focal_length,
            focal_length_35mm: m.focal_length_35mm,
            iso: m.iso.unwrap_or_default().into(),
            gps: m.gps.map(|g| Gps {
                latitude: g.latitude,
                longitude: g.longitude,
                latitude_ref: g.latitude_ref,
                longitude_ref: g.longitude_ref,
                altitude: g.altitude,
                below_sea_level: g.below_sea_level,
                time_stamp: g.time,
                date_stamp: g.date,
            }),
        }
    }
}

/// Reads and decodes the photo at [path]: a raw, JPEG or TIFF. [`close`] frees it. [draft] and [extra_black]: `OpenOptions`.
#[command]
async fn open(
    webview: Webview,
    photos: State<'_, Photos>,
    path: String,
    draft: bool,
    extra_black: f32,
) -> Result<Opened> {
    note(
        &webview,
        if draft {
            "Decoding a draft of"
        } else {
            "Decoding"
        },
        &path,
    );
    let photo = photos.last.fetch_add(1, Ordering::Relaxed) + 1;
    let options = OpenOptions { extra_black, draft };
    let (image, opened) = blocking(move || {
        let bytes = rawboy_host::read_file(&HostPath::parse(&path)?)?;
        let image = loaded()?.open_with(&bytes, options).map_err(failed)?;
        let share = |bytes: &[u8]| {
            let mut shared = SharedBytes::new(&webview, bytes.len())?;
            shared.bytes_mut().copy_from_slice(bytes);
            shared.post()
        };
        let depth_map = match image.depth() {
            None => None,
            Some(d) => Some(Depth {
                width: d.width,
                height: d.height,
                hardware: d.hardware,
                subject_detected: d.subject_detected,
                focus_depth: d.focus_depth.into(),
                data: share(d.data)?,
                millimetres: match d.millimetres {
                    None => None,
                    Some(mm) => {
                        let bytes: Vec<u8> = mm.iter().flat_map(|v| v.to_le_bytes()).collect();
                        Some(share(&bytes)?)
                    }
                },
            }),
        };
        let (full_width, full_height) = (image.full_width(), image.full_height());
        let camera = image.camera();
        let opened = Opened {
            photo,
            width: image.width(),
            height: image.height(),
            full_width,
            full_height,
            description: format!(
                "{camera} · {full_width}×{full_height} · {}",
                image.decoder()
            ),
            camera,
            iso: image.iso().into(),
            baseline_exposure: image.baseline_exposure().map(f64::from),
            clip_level: image.clip_level().into(),
            display_referred: image.display_referred(),
            as_shot_white: image.as_shot_white(),
            lens_name: image.lens_name(),
            lens_info: image.lens_info().to_vec(),
            lens_shading: image.lens_shading().to_vec(),
            metadata: Metadata::of(&image),
            depth_map,
        };
        Ok((Arc::new(RwLock::new(image)), opened))
    })
    .await?;
    photos.open.lock().unwrap().insert(photo, image);
    Ok(opened)
}

#[command]
async fn close(photos: State<'_, Photos>, photo: u32) -> Result<()> {
    let image = photos.open.lock().unwrap().remove(&photo);
    // Freeing hundreds of MB takes a moment too.
    blocking(move || {
        drop(image);
        Ok(())
    })
    .await
}

#[derive(Deserialize)]
struct Region {
    x: usize,
    y: usize,
    width: usize,
    height: usize,
}

impl From<Region> for Rect {
    fn from(r: Region) -> Self {
        Rect {
            x: r.x,
            y: r.y,
            width: r.width,
            height: r.height,
        }
    }
}

/// Shared memory for [region]'s RGB half floats, filled by [fill].
fn pixels(
    webview: &Webview,
    region: Rect,
    fill: impl FnOnce(&mut [u16]) -> rawboy_native::Result<()>,
) -> Result<SharedRef> {
    let bytes = region
        .width
        .checked_mul(region.height)
        .and_then(|n| n.checked_mul(6))
        .ok_or_else(|| HostError::new(ErrorCode::Invalid, format!("too large: {region:?}")))?;
    let mut shared = SharedBytes::new(webview, bytes)?;
    fill(shared.u16s_mut()).map_err(failed)?;
    shared.post()
}

/// [region] of the photo scaled to [width] x [height], as RGB half floats.
#[command]
async fn downsample(
    webview: Webview,
    photos: State<'_, Photos>,
    photo: u32,
    width: usize,
    height: usize,
    region: Region,
    boost: bool,
) -> Result<SharedRef> {
    let image = photos.get(photo)?;
    blocking(move || {
        let region = region.into();
        pixels(&webview, region, |out| {
            image
                .read()
                .unwrap()
                .downsample(width, height, region, boost, out)
        })
    })
    .await
}

/// [region] of the photo at full resolution, as RGB half floats.
#[command]
async fn copy_tile(
    webview: Webview,
    photos: State<'_, Photos>,
    photo: u32,
    region: Region,
) -> Result<SharedRef> {
    let image = photos.get(photo)?;
    blocking(move || {
        let region = region.into();
        pixels(&webview, region, |out| {
            image.read().unwrap().copy_tile(region, out)
        })
    })
    .await
}

/// Luma and colour noise.
#[command]
async fn noise_level(photos: State<'_, Photos>, photo: u32) -> Result<[f64; 2]> {
    let image = photos.get(photo)?;
    blocking(move || {
        let noise = image.read().unwrap().noise();
        Ok([noise.luma.into(), noise.chroma.into()])
    })
    .await
}

/// A request with bytes for a body, too long for JSON, and the rest in an "args" header.
pub fn body<'a, T: DeserializeOwned>(request: &'a Request<'_>) -> Result<(T, &'a [u8])> {
    let invalid = |m: &str| HostError::new(ErrorCode::Invalid, m);
    let InvokeBody::Raw(bytes) = request.body() else {
        return Err(invalid("the body has to come as bytes"));
    };
    let args = request
        .headers()
        .get("args")
        .and_then(|v| serde_json::from_slice(v.as_bytes()).ok())
        .ok_or_else(|| invalid("no args"))?;
    Ok((args, bytes))
}

/// The same with 32-bit floats, one list after the other.
struct Floats<T> {
    args: T,
    values: Vec<f32>,
}

impl<T: DeserializeOwned> Floats<T> {
    fn of(request: &Request<'_>) -> Result<Self> {
        let (args, bytes) = body(request)?;
        let (values, []) = bytes.as_chunks::<4>() else {
            return Err(HostError::new(ErrorCode::Invalid, "not a list of floats"));
        };
        let values = values.iter().map(|b| f32::from_le_bytes(*b)).collect();
        Ok(Self { args, values })
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Detect {
    photo: u32,
    mask_width: usize,
    mask_height: usize,
    face_diameter: f32,
}

/// Blemish candidates on the skin mask in the body: x, y, radius and score of each.
#[command]
async fn detect_blemishes(photos: State<'_, Photos>, request: Request<'_>) -> Result<Vec<f32>> {
    let Floats { args, values } = Floats::<Detect>::of(&request)?;
    let image = photos.get(args.photo)?;
    blocking(move || {
        let skin = SkinMask {
            data: &values,
            width: args.mask_width,
            height: args.mask_height,
        };
        let image = image.read().unwrap();
        let spots = image
            .detect_blemishes(skin, args.face_diameter)
            .map_err(failed)?;
        Ok(spots
            .iter()
            .flat_map(|s| [s.x, s.y, s.radius, s.score])
            .collect())
    })
    .await
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Heal {
    photo: u32,
    /// How many of the body's floats are spots (four each) and how many strokes; the rest is the skin mask.
    spots: usize,
    strokes: usize,
    mask_width: usize,
    mask_height: usize,
}

#[derive(Serialize)]
struct Healed {
    /// x, y, width and height of what changed.
    dirty: Option<[usize; 4]>,
    /// The source used for each stroke.
    sources: Vec<[f32; 2]>,
}

/// Makes the photo's healed pixels match the body's spots and strokes: `RawImage::sync_heal`.
#[command]
async fn sync_heal(photos: State<'_, Photos>, request: Request<'_>) -> Result<Healed> {
    let Floats { args, values } = Floats::<Heal>::of(&request)?;
    let image = photos.get(args.photo)?;
    blocking(move || {
        let lists = values
            .split_at_checked(args.spots)
            .and_then(|(spots, rest)| Some((spots, rest.split_at_checked(args.strokes)?)));
        let Some((spots, (strokes, mask))) = lists else {
            return Err(HostError::new(
                ErrorCode::Invalid,
                "the lists are cut short",
            ));
        };
        let spots: Vec<Spot> = spots
            .as_chunks()
            .0
            .iter()
            .map(|&[x, y, radius, score]| Spot {
                x,
                y,
                radius,
                score,
            })
            .collect();
        let strokes = HealStroke::unpack(strokes).map_err(failed)?;
        let skin = (!mask.is_empty()).then_some(SkinMask {
            data: mask,
            width: args.mask_width,
            height: args.mask_height,
        });
        let mut image = image.write().unwrap();
        let healed = image.sync_heal(&spots, &strokes, skin).map_err(failed)?;
        Ok(Healed {
            dirty: healed.dirty.map(|r| [r.x, r.y, r.width, r.height]),
            sources: healed.sources,
        })
    })
    .await
}

#[derive(Serialize)]
struct Jxl {
    width: usize,
    height: usize,
    /// 8-bit sRGB.
    rgba: SharedRef,
}

/// Decodes the JPEG XL image in the body: a DNG's preview.
#[command]
async fn decode_jxl(webview: Webview, request: Request<'_>) -> Result<Jxl> {
    let InvokeBody::Raw(bytes) = request.body() else {
        return Err(HostError::new(
            ErrorCode::Invalid,
            "the image has to come as bytes",
        ));
    };
    let bytes = bytes.clone();
    blocking(move || {
        let image = loaded()?.decode_jxl(&bytes).map_err(failed)?;
        let mut shared = SharedBytes::new(&webview, image.rgba().len())?;
        shared.bytes_mut().copy_from_slice(image.rgba());
        Ok(Jxl {
            width: image.width(),
            height: image.height(),
            rgba: shared.post()?,
        })
    })
    .await
}
