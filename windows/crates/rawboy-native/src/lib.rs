//! RawBoy's native C++ engine for the Windows host: the C API of `rawboy_native.dll` (`ios/native/rawboy_native.h`) and
//! `rawboy_jpeg.dll` (`rawboy_jpeg.h`) behind safe types.
//!
//! The DLLs are loaded at run time, so a missing or broken one is an [`Error`] from [`Engine::load`] (the app then keeps
//! the WebAssembly decoder) instead of an app that doesn't start.
//!
//! **Every call here blocks**, a decode or a pack for seconds. Call them from a blocking pool
//! (`tauri::async_runtime::spawn_blocking`), never from the UI thread. Decoding and packing move to a thread with a big
//! stack by themselves, so the caller's stack size doesn't matter.

mod downscale;
mod engine;
mod error;
mod image;
mod jpeg;
mod jxl;
mod pack;
mod sys;
mod tiff;

pub use downscale::Downscaler;
pub use engine::Engine;
pub use error::{Error, Result};
pub use image::{
    DepthMap, Gps, HealMode, HealResult, HealStroke, Metadata, Noise, OpenOptions, RawImage, Rect,
    SkinMask, Spot,
};
pub use jpeg::JpegWriter;
pub use jxl::JxlImage;
pub use pack::{CancelToken, PackInfo, PackMode, PackOptions};
pub use tiff::TiffWriter;
