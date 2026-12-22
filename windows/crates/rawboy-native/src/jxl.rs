use std::slice;

use crate::engine::{on_big_stack, Engine};
use crate::error::{Message, Result};
use crate::sys::sdk::SdkApi;

/// A decoded JPEG XL image: 8-bit sRGB RGBA.
pub struct JxlImage {
    api: &'static SdkApi,
    rgba: *mut u8,
    width: usize,
    height: usize,
}

// SAFETY: plain memory this value owns.
unsafe impl Send for JxlImage {}

impl JxlImage {
    pub fn width(&self) -> usize {
        self.width
    }

    pub fn height(&self) -> usize {
        self.height
    }

    pub fn rgba(&self) -> &[u8] {
        // SAFETY: the C API gives width x height x 4 bytes, ours until the drop.
        unsafe { slice::from_raw_parts(self.rgba, self.width * self.height * 4) }
    }
}

impl Drop for JxlImage {
    fn drop(&mut self) {
        unsafe { (self.api.rb_jxl_free)(self.rgba) }
    }
}

impl Engine {
    /// Decodes a JPEG XL codestream or container: the previews of DNG 1.7 files.
    pub fn decode_jxl(&self, bytes: &[u8]) -> Result<JxlImage> {
        let api = self.sdk()?;
        on_big_stack(move || {
            let (mut width, mut height) = (0, 0);
            let mut message = Message::new();
            let rgba = unsafe {
                (api.rb_jxl_decode)(
                    bytes.as_ptr(),
                    bytes.len(),
                    &mut width,
                    &mut height,
                    message.ptr(),
                    message.len(),
                )
            };
            if rgba.is_null() {
                return Err(message.into_error());
            }
            Ok(JxlImage {
                api,
                rgba,
                width: width as usize,
                height: height as usize,
            })
        })
    }
}
