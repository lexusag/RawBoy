//! RawBoy's neural networks outside a browser: ONNX Runtime with DirectML (any DirectX 12 graphics card), or on the processor
//! where that fails. The networks are the web's files, and [`denoise`] is `denoiseTiled` of
//! `web/src/engine/retouch/AiDenoiser.ts`: keep the two in step.
//!
//! All calls block, for seconds.

mod denoise;
mod network;
mod runtime;
#[cfg(all(windows, feature = "warp"))]
mod warp;

pub use denoise::{denoise, tiles, TILE};
pub use network::Network;
pub use runtime::{Model, Output, Processor, Runtime};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Error {
    /// ONNX Runtime's libraries can't be loaded.
    Load(String),
    /// ONNX Runtime refused a model, or failed while running it.
    Model(String),
    /// A call that makes no sense.
    Invalid(String),
    Cancelled,
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Error::Load(m) | Error::Model(m) | Error::Invalid(m) => f.write_str(m),
            Error::Cancelled => f.write_str("cancelled"),
        }
    }
}

impl std::error::Error for Error {}

impl<T> From<ort::Error<T>> for Error {
    fn from(error: ort::Error<T>) -> Self {
        Error::Model(error.to_string())
    }
}

pub type Result<T> = std::result::Result<T, Error>;
