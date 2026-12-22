use std::sync::Mutex;
use std::time::{Duration, Instant};

use crate::{Error, Model, Processor, Result, Runtime};

/// A network that is loaded when it is first needed, on the graphics card if that can run it, and one user at a time.
#[derive(Default)]
pub struct Network(Mutex<State>);

#[derive(Default)]
struct State {
    model: Option<Model>,
    used: Option<Instant>,
    /// The graphics card failed at it once, and would again.
    cpu_only: bool,
}

impl Network {
    /// Does [work] with the network, whose file is [bytes]. If the graphics card fails, [work] is done again on the processor.
    pub fn with<T>(
        &self,
        runtime: &Runtime,
        bytes: impl Fn() -> Result<Vec<u8>>,
        mut work: impl FnMut(&mut Model) -> Result<T>,
    ) -> Result<T> {
        let mut state = self.0.lock().unwrap_or_else(|e| e.into_inner());
        loop {
            let model = match state.model.take() {
                Some(model) => Ok(model),
                None if state.cpu_only => Ok(Model::load(runtime, &bytes()?, Processor::Cpu)?),
                None => Model::load(runtime, &bytes()?, Processor::Graphics),
            };
            let failed = match model {
                Err(e) => e,
                Ok(mut model) => match work(&mut model) {
                    Err(Error::Model(e)) if model.processor() != Processor::Cpu => Error::Model(e),
                    result => {
                        state.model = Some(model);
                        state.used = Some(Instant::now());
                        return result;
                    }
                },
            };
            eprintln!("[ai] on the processor, the graphics card failed: {failed}");
            state.cpu_only = true;
        }
    }

    /// Frees the network's memory if nobody used it for [time]. Returns at once when it is in use.
    pub fn release_after(&self, time: Duration) {
        if let Ok(mut state) = self.0.try_lock() {
            if state.used.is_some_and(|used| used.elapsed() >= time) {
                state.model = None;
            }
        }
    }

    pub fn is_loaded(&self) -> bool {
        self.0.lock().is_ok_and(|state| state.model.is_some())
    }
}
