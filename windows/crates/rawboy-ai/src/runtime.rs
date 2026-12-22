use std::path::Path;
use std::sync::OnceLock;

use ort::environment::Environment;
use ort::ep::{self, directml::PerformancePreference};
use ort::session::builder::{GraphOptimizationLevel, SessionBuilder};
use ort::session::Session;
use ort::value::TensorRef;

use crate::{Error, Result};

/// What runs a network.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Processor {
    /// The fastest graphics card, by DirectML.
    Graphics,
    Cpu,
    /// DirectML on the graphics card that Windows imitates in software: slow, for tests on machines without one.
    #[cfg(all(windows, feature = "warp"))]
    Warp,
}

/// ONNX Runtime, loaded once and for as long as the program runs.
#[derive(Clone)]
pub struct Runtime(Environment);

impl Runtime {
    /// Loads the libraries in [folder]. Windows has an ONNX Runtime of its own, an older one, hence only from there.
    pub fn load(folder: &Path) -> Result<Runtime> {
        static LOADED: OnceLock<Result<Runtime>> = OnceLock::new();
        LOADED.get_or_init(|| Self::load_once(folder)).clone()
    }

    fn load_once(folder: &Path) -> Result<Runtime> {
        let failed = |e: &dyn std::fmt::Display| Error::Load(e.to_string());
        // ONNX Runtime needs it, and would take the one of Windows if the program isn't in this folder.
        #[cfg(windows)]
        ort::util::preload_dylib(folder.join("DirectML.dll")).map_err(|e| failed(&e))?;
        let library = if cfg!(windows) {
            "onnxruntime.dll"
        } else {
            "libonnxruntime.so"
        };
        let environment = ort::init_from(folder.join(library))
            .map_err(|e| failed(&e))?
            .with_name("rawboy")
            // Windows' builds report how they are used to Microsoft unless told not to.
            .with_telemetry(false)
            .build()
            .map_err(|e| failed(&e))?;
        Ok(Runtime(environment))
    }

    /// Whether there is a graphics card that DirectML can use.
    pub fn has_graphics(&self) -> bool {
        self.options(Processor::Graphics).is_ok()
    }

    fn options(&self, processor: Processor) -> Result<SessionBuilder> {
        let options = Session::builder(&self.0)?
            .with_no_environment_execution_providers()?
            .with_optimization_level(GraphOptimizationLevel::All)?;
        if processor == Processor::Cpu {
            // ONNX Runtime 1.24 can't load the depth network with it ("a name which does not exist").
            return Ok(options.with_disabled_optimizers("SimplifiedLayerNormFusion")?);
        }
        // DirectML works only without these two.
        let options = options
            .with_memory_pattern(false)?
            .with_parallel_execution(false)?;
        #[cfg(all(windows, feature = "warp"))]
        if processor == Processor::Warp {
            return crate::warp::add_to(options);
        }
        let graphics = ep::DirectML::default()
            .with_performance_preference(PerformancePreference::HighPerformance)
            .build()
            .error_on_failure();
        Ok(options.with_execution_providers([graphics])?)
    }
}

/// A network, ready to run.
pub struct Model {
    session: Session,
    processor: Processor,
}

/// What a network answers.
pub struct Output {
    pub shape: Vec<usize>,
    pub data: Vec<f32>,
}

impl Model {
    /// Loads the ONNX file in [bytes].
    pub fn load(runtime: &Runtime, bytes: &[u8], processor: Processor) -> Result<Model> {
        let session = runtime.options(processor)?.commit_from_memory(bytes)?;
        Ok(Model { session, processor })
    }

    pub fn processor(&self) -> Processor {
        self.processor
    }

    /// Runs it on its one input, of [shape], for its first output.
    pub fn run(&mut self, shape: [usize; 4], input: &[f32]) -> Result<Output> {
        if shape.iter().product::<usize>() != input.len() {
            return Err(Error::Invalid(format!(
                "{} values for {shape:?}",
                input.len()
            )));
        }
        let input = TensorRef::from_array_view((shape, input))?;
        let outputs = self.session.run(ort::inputs![input])?;
        let (shape, data) = outputs[0].try_extract_tensor::<f32>()?;
        Ok(Output {
            shape: shape.iter().map(|&n| n as usize).collect(),
            data: data.to_vec(),
        })
    }
}
