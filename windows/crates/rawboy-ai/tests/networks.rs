//! The real networks in the real ONNX Runtime. Ignored by default because its libraries aren't in the repository:
//! `RAWBOY_AI_DIR=<folder with them> cargo test --release --features warp -- --include-ignored` (windows/native/fetch_ai_runtime.py gets them).

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use rawboy_ai::{denoise, tiles, Error, Model, Network, Processor, Runtime, TILE};

fn runtime() -> Runtime {
    let folder = std::env::var_os("RAWBOY_AI_DIR").expect("RAWBOY_AI_DIR: ONNX Runtime's folder");
    Runtime::load(Path::new(&folder)).expect("ONNX Runtime loads")
}

fn file(path: &str) -> Vec<u8> {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../..");
    std::fs::read(root.join(path)).unwrap()
}

fn denoiser() -> Vec<u8> {
    file("web/models/rawnind_linear_fp16.onnx")
}

fn depth() -> Vec<u8> {
    file("app-camera/src/main/assets/models/depth_anything_v2_small_q4f16.onnx")
}

/// A grey ramp with noise, as linear RGB: its true value, and what a camera would see.
fn ramp(width: usize, height: usize) -> (Vec<f32>, Vec<u16>) {
    let mut seed = 1u32;
    let clean: Vec<f32> = (0..width * height * 3)
        .map(|i| 0.05 + 0.2 * (i / 3 % width) as f32 / width as f32)
        .collect();
    let noisy = clean
        .iter()
        .map(|v| {
            seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
            let noise = (seed >> 16) as f32 / 65536.0 - 0.5;
            half::f16::from_f32(v + noise * 0.05).to_bits()
        })
        .collect();
    (clean, noisy)
}

fn error_of(pixels: &[u16], clean: &[f32]) -> f32 {
    let sum: f32 = pixels
        .iter()
        .zip(clean)
        .map(|(&p, c)| (half::f16::from_bits(p).to_f32() - c).powi(2))
        .sum();
    (sum / clean.len() as f32).sqrt()
}

#[test]
#[ignore]
fn denoises_a_noisy_ramp() {
    let (width, height) = (700, 512);
    let (clean, noisy) = ramp(width, height);
    let mut model = Model::load(&runtime(), &denoiser(), Processor::Cpu).unwrap();
    let start = Instant::now();
    let run = |input: &[f32]| Ok(model.run([1, 3, TILE, TILE], input)?.data);
    let out = denoise(&noisy, width, height, run, |_| true).unwrap();
    let time = start.elapsed() / tiles(width, height) as u32;
    let (before, after) = (error_of(&noisy, &clean), error_of(&out, &clean));
    println!("on the processor: {time:?} a tile, noise {before:.4} -> {after:.4}");
    assert!(after < before / 3.0, "noise {before} -> {after}");
}

/// What the depth network makes of a picture of waves.
fn depth_of(runtime: &Runtime, processor: Processor) -> Vec<f32> {
    let (width, height) = (518, 350);
    let picture: Vec<f32> = (0..3 * width * height)
        .map(|i| ((i % width) as f32 / 40.0).sin() + ((i / width % height) as f32 / 60.0).cos())
        .collect();
    let mut model = Model::load(runtime, &depth(), processor).unwrap();
    let start = Instant::now();
    let out = model.run([1, 3, height, width], &picture).unwrap();
    println!("Depth, {processor:?}: {:?}", start.elapsed());
    assert_eq!(out.shape, [1, height, width]);
    out.data
}

#[test]
#[ignore]
fn estimates_depth_on_the_processor() {
    let depth = depth_of(&runtime(), Processor::Cpu);
    assert!(depth.iter().all(|v| v.is_finite()));
    assert!(depth.iter().any(|&v| v != depth[0]));
}

#[test]
#[ignore]
fn frees_a_network_nobody_uses() {
    let (runtime, network) = (runtime(), Network::default());
    let mut read = 0;
    for _ in 0..2 {
        let bytes = || Ok(denoiser());
        let work = |model: &mut Model| {
            read += 1;
            model.run([1, 3, TILE, TILE], &vec![0.1; 3 * TILE * TILE])
        };
        let out = network.with(&runtime, bytes, work).unwrap();
        assert_eq!(out.shape, [1, 3, TILE, TILE]);
    }
    network.release_after(Duration::from_secs(60));
    assert!(network.is_loaded());
    network.release_after(Duration::ZERO);
    assert!(!network.is_loaded());
}

#[test]
#[ignore]
fn goes_on_without_the_graphics_card() {
    let (runtime, network) = (runtime(), Network::default());
    let mut tried = vec![];
    let work = |model: &mut Model| {
        tried.push(model.processor());
        match model.processor() {
            Processor::Cpu => Ok(()),
            _ => Err(Error::Model("removed".into())),
        }
    };
    network.with(&runtime, || Ok(denoiser()), work).unwrap();
    assert_eq!(tried.last(), Some(&Processor::Cpu));
    let refused = network.with(
        &runtime,
        || Ok(denoiser()),
        |_| Err::<(), _>(Error::Cancelled),
    );
    assert_eq!(refused, Err(Error::Cancelled));
}

#[test]
#[ignore]
fn refuses_what_is_no_network() {
    let model = Model::load(&runtime(), b"not a network", Processor::Cpu);
    assert!(matches!(model, Err(Error::Model(_))));
    let mut model = Model::load(&runtime(), &denoiser(), Processor::Cpu).unwrap();
    let refused = model.run([1, 3, TILE, TILE], &[0.0]);
    assert!(matches!(refused, Err(Error::Invalid(_))));
}

/// DirectML's arithmetic against the processor's, on the graphics card Windows imitates: machines that build this have no other.
#[cfg(all(windows, feature = "warp"))]
#[test]
#[ignore]
fn directml_answers_as_the_processor_does() {
    let runtime = runtime();
    let (_, noisy) = ramp(TILE, TILE);
    let denoised = |processor| {
        let mut model = Model::load(&runtime, &denoiser(), processor).unwrap();
        let start = Instant::now();
        let run = |input: &[f32]| Ok(model.run([1, 3, TILE, TILE], input)?.data);
        let out = denoise(&noisy, TILE, TILE, run, |_| true).unwrap();
        println!("AI denoise, {processor:?}: {:?} a tile", start.elapsed());
        out.iter()
            .map(|&v| half::f16::from_bits(v).to_f32())
            .collect()
    };
    compare(
        "AI denoise",
        denoised(Processor::Warp),
        denoised(Processor::Cpu),
        0.002,
    );

    compare(
        "Depth",
        near_to_far(depth_of(&runtime, Processor::Warp)),
        near_to_far(depth_of(&runtime, Processor::Cpu)),
        0.01,
    );
}

/// The answer stretched over its 2nd..98th percentiles, as the app uses it (`toDepth` in DepthEstimator.ts). DirectML adds up in
/// 16 bits and the processor in 32, which moves and scales the whole answer by a few per cent, and its shape much less.
#[cfg(all(windows, feature = "warp"))]
fn near_to_far(depth: Vec<f32>) -> Vec<f32> {
    let mut sorted = depth.clone();
    sorted.sort_by(f32::total_cmp);
    let at = |share: f32| sorted[(sorted.len() as f32 * share) as usize];
    let (low, high) = (at(0.02), at(0.98));
    depth
        .iter()
        .map(|v| ((v - low) / (high - low)).clamp(0.0, 1.0))
        .collect()
}

/// Their average difference may be [most] of the picture's range.
#[cfg(all(windows, feature = "warp"))]
fn compare(what: &str, ours: Vec<f32>, theirs: Vec<f32>, most: f32) {
    let (low, high) = theirs
        .iter()
        .fold((f32::MAX, f32::MIN), |(l, h), &v| (l.min(v), h.max(v)));
    let sum: f32 = ours.iter().zip(&theirs).map(|(a, b)| (a - b).abs()).sum();
    let apart = sum / theirs.len() as f32 / (high - low);
    println!("{what}: {apart} of the range apart on average");
    assert!(apart <= most, "{what}: {apart}");
}
