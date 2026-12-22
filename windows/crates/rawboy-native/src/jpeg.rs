use std::path::Path;

use crate::engine::{Api, Engine, NewFile};
use crate::error::{Error, Message, Result};
use crate::image::int;
use crate::sys::jpeg::RBJpegEncoder;

/// Writes a JPEG with jpegli (4:4:4) from 16-bit RGB rows as they come. Dropped before [`JpegWriter::finish`], or when
/// that fails, it removes the file.
pub struct JpegWriter {
    api: &'static Api,
    /// NULL once finished.
    encoder: *mut RBJpegEncoder,
    /// Dropped after the encoder has closed the file (Windows can't remove an open one).
    file: Option<NewFile>,
    row_len: usize,
    rows_left: usize,
}

// SAFETY: the encoder has no ties to a thread, and every use takes `&mut self` or `self`.
unsafe impl Send for JpegWriter {}

impl Engine {
    /// Starts a JPEG at [path], which must not exist yet.
    pub fn jpeg_writer(
        &self,
        path: &Path,
        width: usize,
        height: usize,
        quality: u8,
    ) -> Result<JpegWriter> {
        // 65535: the format's limit per side.
        if !(1..=65535).contains(&width)
            || !(1..=65535).contains(&height)
            || !(1..=100).contains(&quality)
        {
            return Err(Error::Invalid(format!(
                "cannot write a {width} x {height} JPEG at quality {quality}"
            )));
        }
        let (file, utf8) = NewFile::create(path)?;
        let mut message = Message::new();
        let encoder = unsafe {
            (self.api.jpeg.rb_jpeg_begin)(
                utf8.as_ptr(),
                int(width)?,
                int(height)?,
                quality.into(),
                message.ptr(),
                message.len(),
            )
        };
        if encoder.is_null() {
            return Err(message.into_error());
        }
        Ok(JpegWriter {
            api: self.api,
            encoder,
            file: Some(file),
            row_len: width * 3,
            rows_left: height,
        })
    }
}

impl JpegWriter {
    /// Adds the photo's EXIF ("Exif\0\0" and a TIFF block). Call before the first [`JpegWriter::write_rows`].
    pub fn write_exif(&mut self, payload: &[u8]) -> Result<()> {
        let mut message = Message::new();
        let ok = unsafe {
            (self.api.jpeg.rb_jpeg_write_exif)(
                self.encoder,
                payload.as_ptr(),
                payload.len(),
                message.ptr(),
                message.len(),
            )
        };
        ok.then_some(()).ok_or_else(|| message.into_error())
    }

    /// Appends whole rows of interleaved, display-encoded RGB (0..65535).
    pub fn write_rows(&mut self, samples: &[u16]) -> Result<()> {
        let rows = samples.len() / self.row_len;
        // The encoder never returns when it gets more rows than the picture has.
        if !samples.len().is_multiple_of(self.row_len) || rows > self.rows_left {
            return Err(Error::Invalid(format!(
                "{} samples are not whole rows of {}, or more than the {} still missing",
                samples.len(),
                self.row_len,
                self.rows_left
            )));
        }
        if rows == 0 {
            return Ok(());
        }
        let mut message = Message::new();
        let ok = unsafe {
            (self.api.jpeg.rb_jpeg_write_rows)(
                self.encoder,
                samples.as_ptr(),
                int(rows)?,
                message.ptr(),
                message.len(),
            )
        };
        if !ok {
            return Err(message.into_error());
        }
        self.rows_left -= rows;
        Ok(())
    }

    /// Completes the file. Every row must have been written.
    pub fn finish(mut self) -> Result<()> {
        if self.rows_left > 0 {
            return Err(Error::Invalid(format!("{} rows missing", self.rows_left)));
        }
        let mut message = Message::new();
        // Frees the encoder, also when it fails.
        let encoder = std::mem::replace(&mut self.encoder, std::ptr::null_mut());
        if !unsafe { (self.api.jpeg.rb_jpeg_finish)(encoder, message.ptr(), message.len()) } {
            return Err(message.into_error());
        }
        if let Some(file) = self.file.take() {
            file.keep();
        }
        Ok(())
    }
}

impl Drop for JpegWriter {
    fn drop(&mut self) {
        if !self.encoder.is_null() {
            unsafe { (self.api.jpeg.rb_jpeg_abort)(self.encoder) };
        }
    }
}
