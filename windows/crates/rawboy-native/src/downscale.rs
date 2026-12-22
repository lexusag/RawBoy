use crate::engine::{Api, Engine};
use crate::error::{Error, Result};
use crate::image::int;
use crate::sys::jpeg::RBDownscaler;

/// Shrinks a picture by exact area averaging while it streams in, band by band. Samples are interleaved 16-bit RGB.
pub struct Downscaler {
    api: &'static Api,
    handle: *mut RBDownscaler,
    in_row: usize,
    out_row: usize,
    rows_left: usize,
}

// SAFETY: plain memory with no ties to a thread, and every use takes `&mut self` or `self`.
unsafe impl Send for Downscaler {}

impl Engine {
    /// From [from] to [to], width and height each; it can't enlarge.
    pub fn downscaler(&self, from: (usize, usize), to: (usize, usize)) -> Result<Downscaler> {
        let fits = |from: usize, to: usize| (1..=from).contains(&to);
        if !fits(from.0, to.0) || !fits(from.1, to.1) {
            return Err(Error::Invalid(format!(
                "cannot downscale {from:?} to {to:?}"
            )));
        }
        let handle = unsafe {
            (self.api.jpeg.rb_downscaler_create)(
                int(from.0)?,
                int(from.1)?,
                int(to.0)?,
                int(to.1)?,
                0.0,
            )
        };
        if handle.is_null() {
            return Err(Error::Engine("not enough memory to downscale".into()));
        }
        Ok(Downscaler {
            api: self.api,
            handle,
            in_row: from.0 * 3,
            out_row: to.0 * 3,
            rows_left: from.1,
        })
    }
}

impl Downscaler {
    /// Adds whole rows; returns the rows that are finished with them, perhaps none.
    pub fn push(&mut self, samples: &[u16]) -> Result<Vec<u16>> {
        let rows = samples.len() / self.in_row;
        if !samples.len().is_multiple_of(self.in_row) || rows > self.rows_left {
            return Err(Error::Invalid(format!(
                "{} samples are not whole rows of {}, or more than the {} still missing",
                samples.len(),
                self.in_row,
                self.rows_left
            )));
        }
        let rows = int(rows)?;
        let out = self.rows(rows, |api, handle, out| unsafe {
            (api.jpeg.rb_downscaler_push)(handle, samples.as_ptr(), rows, out)
        });
        self.rows_left -= samples.len() / self.in_row;
        Ok(out)
    }

    /// The rows still missing. Every row must have been pushed.
    pub fn finish(mut self) -> Result<Vec<u16>> {
        if self.rows_left > 0 {
            return Err(Error::Invalid(format!("{} rows missing", self.rows_left)));
        }
        Ok(self.rows(1, |api, handle, out| unsafe {
            (api.jpeg.rb_downscaler_finish)(handle, out)
        }))
    }

    /// What [write] gives for [rows] more rows; it returns how many it wrote.
    fn rows(
        &mut self,
        rows: i32,
        write: impl FnOnce(&Api, *mut RBDownscaler, *mut u16) -> i32,
    ) -> Vec<u16> {
        let most = unsafe { (self.api.jpeg.rb_downscaler_max_output_rows)(self.handle, rows) };
        let mut out = vec![0; most.max(0) as usize * self.out_row];
        let written = write(self.api, self.handle, out.as_mut_ptr());
        out.truncate(written.max(0) as usize * self.out_row);
        out
    }
}

impl Drop for Downscaler {
    fn drop(&mut self) {
        unsafe { (self.api.jpeg.rb_downscaler_destroy)(self.handle) };
    }
}
