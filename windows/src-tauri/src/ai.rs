//! The neural networks for the page (`NativeAi.ts`): AI denoise and the depth estimate on the graphics card by DirectML, or on the
//! processor. The networks are the files the page has too, inside the app.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, Once};
use std::time::{Duration, Instant};

use rawboy_ai::{denoise, tiles, Error, Model, Network, Processor, Runtime, TILE};
use rawboy_host::{ErrorCode, HostError, Result, SharedBytes, SharedRef};
use serde::Serialize;
use tauri::ipc::Channel;
use tauri::{command, AppHandle, State, Webview};

use crate::photos::{app_folder, blocking, failed};
use crate::rows::{RowMemory, SharedRows};

const DENOISER: &str = "models/rawnind_linear_fp16.onnx";
const DEPTH: &str = "models/depth_anything_v2_small_q4f16.onnx";
/// As long as the web keeps them.
const KEEP: Duration = Duration::from_secs(30);

#[derive(Default)]
pub struct Ai {
    denoiser: Arc<Network>,
    depth: Arc<Network>,
    tidying: Once,
    /// The page's denoise jobs, by its numbers: true stops one.
    jobs: Mutex<HashMap<u32, Arc<AtomicBool>>>,
}

impl Ai {
    /// For a page that is gone.
    pub fn clear(&self) {
        for (_, stopped) in self.jobs.lock().unwrap().drain() {
            stopped.store(true, Ordering::Relaxed);
        }
    }

    /// Made by whoever comes first: a job can be stopped before it has begun.
    fn job(&self, job: u32) -> Arc<AtomicBool> {
        self.jobs.lock().unwrap().entry(job).or_default().clone()
    }

    /// From now on, frees networks nobody uses: they take hundreds of MB on the graphics card.
    fn tidy(&self) {
        self.tidying.call_once(|| {
            let networks = [self.denoiser.clone(), self.depth.clone()];
            std::thread::spawn(move || loop {
                std::thread::sleep(KEEP / 3);
                networks.iter().for_each(|n| n.release_after(KEEP));
            });
        });
    }
}

fn runtime() -> Result<Runtime> {
    Runtime::load(&app_folder()?).map_err(ai_failed)
}

fn ai_failed(error: Error) -> HostError {
    match error {
        Error::Invalid(m) => HostError::new(ErrorCode::Invalid, m),
        e => failed(e),
    }
}

fn file(app: &AppHandle, path: &str) -> rawboy_ai::Result<Vec<u8>> {
    let asset = app.asset_resolver().get(path.into());
    asset
        .map(|a| a.bytes)
        .ok_or_else(|| Error::Load(format!("{path} is not in this build")))
}

/// `provider` in `AiDenoiser.ts`.
fn name_of(model: &Model) -> &'static str {
    match model.processor() {
        Processor::Graphics => "directml",
        Processor::Cpu => "cpu",
    }
}

#[derive(Serialize)]
pub struct AiInfo {
    /// There is a graphics card for it.
    graphics: bool,
}

/// Loads ONNX Runtime. An error means that the page has to run the networks by itself.
#[command]
pub async fn ai() -> Result<AiInfo> {
    blocking(|| {
        let graphics = runtime()?.has_graphics();
        Ok(AiInfo { graphics })
    })
    .await
}

#[derive(Clone, Serialize)]
pub struct Progress {
    done: usize,
    total: usize,
    provider: &'static str,
}

#[derive(Serialize)]
pub struct Denoised {
    pixels: SharedRef,
    provider: &'static str,
    tiles: usize,
    /// Of all tiles, without the wait for the network.
    milliseconds: f64,
}

/// Denoises [width] x [height] RGB half floats in [rows].
#[command]
#[allow(clippy::too_many_arguments)]
pub async fn ai_denoise(
    app: AppHandle,
    webview: Webview,
    ai: State<'_, Ai>,
    memory: State<'_, RowMemory>,
    job: u32,
    rows: SharedRows,
    width: usize,
    height: usize,
    progress: Channel<Progress>,
) -> Result<Denoised> {
    rawboy_shell::note(&app, &format!("AI denoise of {width} × {height}"));
    let pixels = memory.read(rows)?;
    let stopped = ai.job(job);
    let network = ai.denoiser.clone();
    ai.tidy();
    let result = blocking(move || {
        let total = tiles(width, height);
        let work = |model: &mut Model| {
            let provider = name_of(model);
            // Never fails for the page's sake: it may be gone.
            let tell = |done| {
                let _ = progress.send(Progress {
                    done,
                    total,
                    provider,
                });
                !stopped.load(Ordering::Relaxed)
            };
            if !tell(0) {
                return Err(Error::Cancelled);
            }
            let start = Instant::now();
            let run = |input: &[f32]| Ok(model.run([1, 3, TILE, TILE], input)?.data);
            let pixels = denoise(&pixels, width, height, run, tell)?;
            Ok((pixels, provider, start.elapsed()))
        };
        let (pixels, provider, time) = network
            .with(&runtime()?, || file(&app, DENOISER), work)
            .map_err(ai_failed)?;
        let mut shared = SharedBytes::new(&webview, pixels.len() * 2)?;
        shared.u16s_mut().copy_from_slice(&pixels);
        Ok(Denoised {
            pixels: shared.post()?,
            provider,
            tiles: total,
            milliseconds: time.as_secs_f64() * 1000.0,
        })
    })
    .await;
    ai.jobs.lock().unwrap().remove(&job);
    result
}

/// Stops a denoise job after the tile it is at.
#[command]
pub fn ai_cancel(ai: State<'_, Ai>, job: u32) {
    ai.job(job).store(true, Ordering::Relaxed);
}

#[derive(Serialize)]
pub struct DepthMap {
    width: usize,
    height: usize,
    /// 32-bit floats, larger is nearer.
    data: SharedRef,
    provider: &'static str,
    milliseconds: f64,
}

/// Estimates the depth of [width] x [height] pixels in [rows]: three planes of 32-bit floats, as the network wants them.
#[command]
pub async fn ai_depth(
    app: AppHandle,
    webview: Webview,
    ai: State<'_, Ai>,
    memory: State<'_, RowMemory>,
    rows: SharedRows,
    width: usize,
    height: usize,
) -> Result<DepthMap> {
    rawboy_shell::note(&app, "Depth estimate");
    let halves = memory.read(rows)?;
    let network = ai.depth.clone();
    ai.tidy();
    blocking(move || {
        let picture: Vec<f32> = halves
            .as_chunks()
            .0
            .iter()
            .map(|&[low, high]| f32::from_bits(u32::from(high) << 16 | u32::from(low)))
            .collect();
        let work = |model: &mut Model| {
            let start = Instant::now();
            let depth = model.run([1, 3, height, width], &picture)?;
            Ok((depth, name_of(model), start.elapsed()))
        };
        let (depth, provider, time) = network
            .with(&runtime()?, || file(&app, DEPTH), work)
            .map_err(ai_failed)?;
        let &[_, height, width] = &depth.shape[..] else {
            return Err(failed(format!("a depth map of {:?}", depth.shape)));
        };
        let mut shared = SharedBytes::new(&webview, depth.data.len() * 4)?;
        for (to, v) in shared
            .bytes_mut()
            .as_chunks_mut()
            .0
            .iter_mut()
            .zip(depth.data)
        {
            *to = v.to_le_bytes();
        }
        Ok(DepthMap {
            width,
            height,
            data: shared.post()?,
            provider,
            milliseconds: time.as_secs_f64() * 1000.0,
        })
    })
    .await
}
