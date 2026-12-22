//! Photos decoded by the native engine (`rawboy_native.dll`) for the page: the commands `NativeDecoder.ts` calls in place of
//! the WebAssembly worker. The decoded photo stays here; the page gets copies of what it draws, in shared memory.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use rawboy_host::{ErrorCode, HostError, HostPath, Result, SharedBytes, SharedRef};
use rawboy_native::{Engine, RawImage, Rect};
use serde::{Deserialize, Serialize};
use tauri::plugin::{Builder, TauriPlugin};
use tauri::webview::PageLoadEvent;
use tauri::{command, generate_handler, Manager, State, Webview, Wry};

pub fn init() -> TauriPlugin<Wry> {
    Builder::new("photos")
        .invoke_handler(generate_handler![
            engine,
            open,
            close,
            downsample,
            copy_tile,
            noise_level
        ])
        .setup(|app, _| {
            app.manage(Photos::default());
            Ok(())
        })
        .on_page_load(|webview, page| {
            // A page that is gone can't close its photos itself.
            if page.event() == PageLoadEvent::Started {
                webview.state::<Photos>().open.lock().unwrap().clear();
            }
        })
        .build()
}

/// The photos the page has open, by number.
#[derive(Default)]
struct Photos {
    last: AtomicU32,
    open: Mutex<HashMap<u32, Arc<RawImage>>>,
}

impl Photos {
    fn get(&self, photo: u32) -> Result<Arc<RawImage>> {
        let open = self.open.lock().unwrap();
        open.get(&photo)
            .cloned()
            .ok_or_else(|| HostError::new(ErrorCode::Invalid, "image closed"))
    }
}

fn failed(error: impl std::fmt::Display) -> HostError {
    HostError::new(ErrorCode::Io, error.to_string())
}

async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> Result<T> + Send + 'static,
) -> Result<T> {
    tauri::async_runtime::spawn_blocking(work)
        .await
        .unwrap_or_else(|e| Err(failed(e)))
}

/// The engine, from the DLLs beside the app.
fn loaded() -> Result<Engine> {
    static ENGINE: OnceLock<std::result::Result<Engine, String>> = OnceLock::new();
    let engine = ENGINE.get_or_init(|| {
        let app = std::env::current_exe().map_err(|e| e.to_string())?;
        let folder = app.parent().ok_or("the app has no folder")?;
        Engine::load(folder).map_err(|e| e.to_string())
    });
    engine.clone().map_err(failed)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct EngineInfo {
    dng_sdk: bool,
}

/// Loads the engine. An error means that the page has to decode by itself.
#[command]
async fn engine() -> Result<EngineInfo> {
    blocking(|| {
        let engine = loaded()?;
        Ok(EngineInfo {
            dng_sdk: engine.has_dng_sdk(),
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

/// Reads and decodes the photo at [path]: a raw, JPEG or TIFF. [`close`] frees it.
#[command]
async fn open(webview: Webview, photos: State<'_, Photos>, path: String) -> Result<Opened> {
    let photo = photos.last.fetch_add(1, Ordering::Relaxed) + 1;
    let (image, opened) = blocking(move || {
        let bytes = rawboy_host::read_file(&HostPath::parse(&path)?)?;
        let image = loaded()?.open(&bytes).map_err(failed)?;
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
        let (width, height, camera) = (image.width(), image.height(), image.camera());
        let opened = Opened {
            photo,
            width,
            height,
            description: format!("{camera} · {width}×{height} · {}", image.decoder()),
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
        Ok((Arc::new(image), opened))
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
            image.downsample(width, height, region, boost, out)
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
        pixels(&webview, region, |out| image.copy_tile(region, out))
    })
    .await
}

/// Luma and colour noise.
#[command]
async fn noise_level(photos: State<'_, Photos>, photo: u32) -> Result<[f64; 2]> {
    let image = photos.get(photo)?;
    blocking(move || {
        let noise = image.noise();
        Ok([noise.luma.into(), noise.chroma.into()])
    })
    .await
}
