use std::ffi::c_int;
use std::{ptr, slice};

use crate::engine::{on_big_stack, Api, Engine};
use crate::error::{text_at, Error, Message, Result};
use crate::sys::native::{RBImage, RBMetadata};

/// A decoded photo in native memory: linear Rec.2020 RGB half floats, white balanced as shot, upright.
pub struct RawImage {
    api: &'static Api,
    handle: *mut RBImage,
}

// SAFETY: the handle is plain memory with no ties to a thread. Everything through `&self` only reads it; healing, which
// writes, takes `&mut self`.
unsafe impl Send for RawImage {}
unsafe impl Sync for RawImage {}

/// How to decode a photo.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct OpenOptions {
    /// Black to take off beyond the file's, as a fraction of the white range.
    pub extra_black: f32,
    /// Half size without demosaic, 2-4x faster, for small copies and the noise only. Raws without a colour filter array decode
    /// in full.
    pub draft: bool,
}

/// Noise in the denoise domain (the shader's square root), zero when it wasn't measured (small or not a raw).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Noise {
    pub luma: f32,
    pub chroma: f32,
}

/// Pixels, from the top left.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Rect {
    pub x: usize,
    pub y: usize,
    pub width: usize,
    pub height: usize,
}

/// Skin probabilities (0..1) over the whole photo, at any size from 2 x 2.
#[derive(Debug, Clone, Copy)]
pub struct SkinMask<'a> {
    pub data: &'a [f32],
    pub width: usize,
    pub height: usize,
}

/// A blemish to heal, in full-resolution pixels. A negative radius is a shadowed bump.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Spot {
    pub x: f32,
    pub y: f32,
    pub radius: f32,
    pub score: f32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HealMode {
    Heal = 0,
    Clone = 1,
    Spot = 2,
    Relief = 3,
}

/// A healing brush stroke, in full-resolution pixels.
#[derive(Debug, Clone, PartialEq)]
pub struct HealStroke {
    pub points: Vec<[f32; 2]>,
    pub radius: f32,
    /// Where the first point's replacement comes from; `None` lets the engine choose.
    pub source: Option<[f32; 2]>,
    /// 0..1
    pub feather: f32,
    /// 0..1
    pub opacity: f32,
    pub mode: HealMode,
}

impl HealStroke {
    /// Reads strokes laid out one after the other, as the page keeps them: eight numbers each (points, radius, whether it has
    /// a source, source x and y, feather, opacity, mode), then the points.
    pub fn unpack(mut packed: &[f32]) -> Result<Vec<HealStroke>> {
        let broken = || Error::Invalid("the strokes are cut short".into());
        let mut strokes = Vec::new();
        while !packed.is_empty() {
            let (head, rest) = packed.split_first_chunk::<8>().ok_or_else(broken)?;
            let [count, radius, has_source, x, y, feather, opacity, mode] = *head;
            // A cast ends at 0 and at the largest number: no points are refused when healing, too many by the split.
            let floats = (count as usize).saturating_mul(2);
            let (points, rest) = rest.split_at_checked(floats).ok_or_else(broken)?;
            packed = rest;
            strokes.push(HealStroke {
                points: points.as_chunks::<2>().0.to_vec(),
                radius,
                source: (has_source > 0.5).then_some([x, y]),
                feather,
                opacity,
                mode: match mode as i32 {
                    1 => HealMode::Clone,
                    2 => HealMode::Spot,
                    3 => HealMode::Relief,
                    _ => HealMode::Heal,
                },
            });
        }
        Ok(strokes)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct HealResult {
    /// What changed, `None` when nothing did.
    pub dirty: Option<Rect>,
    /// The source used for each stroke.
    pub sources: Vec<[f32; 2]>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Gps {
    /// Degrees, minutes, seconds.
    pub latitude: [f64; 3],
    pub longitude: [f64; 3],
    /// 'N' or 'S'
    pub latitude_ref: char,
    /// 'E' or 'W'
    pub longitude_ref: char,
    /// Metres.
    pub altitude: Option<f64>,
    pub below_sea_level: bool,
    /// The fix's UTC hours, minutes, seconds.
    pub time: Option<[f64; 3]>,
    /// The fix's UTC date, "YYYY:MM:DD"; empty if unknown.
    pub date: String,
}

/// The photo's EXIF essentials; unknown texts are empty, unknown numbers `None`.
#[derive(Debug, Clone, PartialEq)]
pub struct Metadata {
    pub make: String,
    pub model: String,
    pub lens_make: String,
    pub lens_model: String,
    pub artist: String,
    pub copyright: String,
    /// "YYYY:MM:DD HH:MM:SS"
    pub date_time_original: String,
    pub sub_sec_time_original: String,
    pub offset_time_original: String,
    /// Seconds.
    pub exposure_time: Option<f64>,
    pub f_number: Option<f64>,
    /// EV
    pub exposure_bias: Option<f64>,
    /// Millimetres.
    pub focal_length: Option<f64>,
    pub focal_length_35mm: Option<f64>,
    pub iso: Option<f32>,
    pub gps: Option<Gps>,
}

/// The depth map RawBoy Camera saved in the DNG: upright, 0 = near and 255 = far.
#[derive(Debug, Clone, Copy)]
pub struct DepthMap<'a> {
    pub width: usize,
    pub height: usize,
    /// From a depth sensor, not an estimate.
    pub hardware: bool,
    pub subject_detected: bool,
    /// The depth the camera focused on, 0..1.
    pub focus_depth: f32,
    pub data: &'a [u8],
    /// Distance per pixel (0 unknown, 65535 farther).
    pub millimetres: Option<&'a [u16]>,
}

/// An image side as the C API takes it.
pub(crate) fn int(n: usize) -> Result<c_int> {
    c_int::try_from(n).map_err(|_| Error::Invalid(format!("too large: {n}")))
}

/// How many samples [width] x [height] RGB takes.
fn rgb_len(width: usize, height: usize) -> Result<usize> {
    width
        .checked_mul(height)
        .and_then(|n| n.checked_mul(3))
        .ok_or_else(|| Error::Invalid(format!("too large: {width} x {height}")))
}

fn check_len(len: usize, wanted: usize) -> Result<()> {
    if len == wanted {
        Ok(())
    } else {
        Err(Error::Invalid(format!(
            "buffer holds {len} samples, not {wanted}"
        )))
    }
}

/// # Safety
/// [data] is NULL or points at [count] values that live and don't change for `'a`.
unsafe fn borrowed<'a, T>(data: *const T, count: usize) -> &'a [T] {
    if data.is_null() || count == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(data, count) }
    }
}

impl Engine {
    /// Decodes a raw, JPEG or TIFF from its bytes. Seconds of work: see the crate's note on threads.
    pub fn open(&self, bytes: &[u8]) -> Result<RawImage> {
        self.open_with(bytes, OpenOptions::default())
    }

    pub fn open_with(&self, bytes: &[u8], options: OpenOptions) -> Result<RawImage> {
        let api = self.api;
        let open = if options.draft {
            api.native.rb_open_draft
        } else {
            api.native.rb_open
        };
        on_big_stack(move || {
            let mut message = Message::new();
            let handle = unsafe {
                open(
                    bytes.as_ptr(),
                    bytes.len(),
                    options.extra_black,
                    message.ptr(),
                    message.len(),
                )
            };
            if handle.is_null() {
                return Err(message.into_error());
            }
            Ok(RawImage { api, handle })
        })
    }
}

impl RawImage {
    pub fn width(&self) -> usize {
        unsafe { (self.api.native.rb_width)(self.handle) as usize }
    }

    pub fn height(&self) -> usize {
        unsafe { (self.api.native.rb_height)(self.handle) as usize }
    }

    /// The photo's width at full resolution: [`RawImage::width`] unless this is a draft.
    pub fn full_width(&self) -> usize {
        unsafe { (self.api.native.rb_full_width)(self.handle) as usize }
    }

    pub fn full_height(&self) -> usize {
        unsafe { (self.api.native.rb_full_height)(self.handle) as usize }
    }

    /// A JPEG or TIFF taken back to scene light, not a raw.
    pub fn display_referred(&self) -> bool {
        unsafe { (self.api.native.rb_display_referred)(self.handle) }
    }

    /// As-shot white, CIE 1931 xy.
    pub fn as_shot_white(&self) -> [f64; 2] {
        let mut xy = [0.0; 2];
        unsafe { (self.api.native.rb_as_shot_white)(self.handle, xy.as_mut_ptr()) };
        xy
    }

    /// 0 when unknown.
    pub fn iso(&self) -> f32 {
        unsafe { (self.api.native.rb_iso)(self.handle) }
    }

    /// DNG BaselineExposure in EV, already in the pixels.
    pub fn baseline_exposure(&self) -> Option<f32> {
        let ev = unsafe { (self.api.native.rb_baseline_exposure)(self.handle) };
        (!ev.is_nan()).then_some(ev)
    }

    /// The value of blown highlights, 0 when unknown.
    pub fn clip_level(&self) -> f32 {
        unsafe { (self.api.native.rb_clip_level)(self.handle) }
    }

    pub fn camera(&self) -> String {
        unsafe { text_at((self.api.native.rb_camera)(self.handle)) }
    }

    /// Which decoder read the file, e.g. "LibRaw 0.21.3-Release".
    pub fn decoder(&self) -> String {
        unsafe { text_at((self.api.native.rb_decoder)(self.handle)) }
    }

    pub fn lens_name(&self) -> String {
        unsafe { text_at((self.api.native.rb_lens_name)(self.handle)) }
    }

    /// The file's lens corrections, the 41 numbers every port's `LensInfo` reads (`rb_lens_info`).
    pub fn lens_info(&self) -> [f64; 41] {
        let mut values = [0.0; 41];
        unsafe { (self.api.native.rb_lens_info)(self.handle, values.as_mut_ptr()) };
        values
    }

    /// The lens shading gains (rows x columns from `lens_info`), empty when the file has none.
    pub fn lens_shading(&self) -> &[f32] {
        let mut count = 0;
        unsafe {
            let gains = (self.api.native.rb_lens_shading)(self.handle, &mut count);
            borrowed(gains, count)
        }
    }

    pub fn metadata(&self) -> Metadata {
        // SAFETY: a C struct of numbers and pointers, which rb_metadata fills completely.
        let m: RBMetadata = unsafe {
            let mut m = std::mem::zeroed();
            (self.api.native.rb_metadata)(self.handle, &mut m);
            m
        };
        let known = |v: f64| (!v.is_nan()).then_some(v);
        unsafe {
            Metadata {
                make: text_at(m.make),
                model: text_at(m.model),
                lens_make: text_at(m.lensMake),
                lens_model: text_at(m.lensModel),
                artist: text_at(m.artist),
                copyright: text_at(m.copyright),
                date_time_original: text_at(m.dateTimeOriginal),
                sub_sec_time_original: text_at(m.subSecTimeOriginal),
                offset_time_original: text_at(m.offsetTimeOriginal),
                exposure_time: known(m.exposureTime),
                f_number: known(m.fNumber),
                exposure_bias: known(m.exposureBias),
                focal_length: known(m.focalLength),
                focal_length_35mm: known(m.focalLength35mm),
                iso: (m.iso > 0.0).then_some(m.iso),
                gps: m.hasGps.then(|| Gps {
                    latitude: m.gpsLatitude,
                    longitude: m.gpsLongitude,
                    latitude_ref: m.gpsLatitudeRef as u8 as char,
                    longitude_ref: m.gpsLongitudeRef as u8 as char,
                    altitude: known(m.gpsAltitude),
                    below_sea_level: m.gpsBelowSeaLevel,
                    time: (!m.gpsTimeStamp[0].is_nan()).then_some(m.gpsTimeStamp),
                    date: text_at(m.gpsDateStamp),
                }),
            }
        }
    }

    pub fn depth(&self) -> Option<DepthMap<'_>> {
        let native = &self.api.native;
        let mut info = [0i32; 5];
        unsafe {
            if !(native.rb_depth_info)(self.handle, info.as_mut_ptr()) {
                return None;
            }
            let mut count = 0;
            let data = (native.rb_depth_data)(self.handle, &mut count);
            let data = borrowed(data, count);
            let mut count = 0;
            let millimetres = (native.rb_depth_millimetres)(self.handle, &mut count);
            let millimetres = borrowed(millimetres, count);
            Some(DepthMap {
                width: info[0] as usize,
                height: info[1] as usize,
                hardware: info[2] != 0,
                subject_detected: info[3] != 0,
                focus_depth: info[4] as f32 / 65535.0,
                data,
                millimetres: (!millimetres.is_empty()).then_some(millimetres),
            })
        }
    }

    /// Copies a full-resolution region into [out]: RGB half floats, tightly packed, exactly its size.
    pub fn copy_tile(&self, rect: Rect, out: &mut [u16]) -> Result<()> {
        check_len(out.len(), rgb_len(rect.width, rect.height)?)?;
        let ok = unsafe {
            (self.api.native.rb_copy_tile)(
                self.handle,
                int(rect.x)?,
                int(rect.y)?,
                int(rect.width)?,
                int(rect.height)?,
                out.as_mut_ptr(),
            )
        };
        ok.then_some(()).ok_or_else(|| {
            Error::Invalid(format!(
                "{rect:?} is not inside the {} x {} image",
                self.width(),
                self.height()
            ))
        })
    }

    /// Copies [region] of the photo scaled to [width] x [height] by area average into [out]: RGB half floats, tightly
    /// packed, exactly the region's size. [boost_highlights] makes it a bloom source.
    pub fn downsample(
        &self,
        width: usize,
        height: usize,
        region: Rect,
        boost_highlights: bool,
        out: &mut [u16],
    ) -> Result<()> {
        check_len(out.len(), rgb_len(region.width, region.height)?)?;
        let ok = unsafe {
            (self.api.native.rb_downsample_region)(
                self.handle,
                int(width)?,
                int(height)?,
                int(region.x)?,
                int(region.y)?,
                int(region.width)?,
                int(region.height)?,
                out.as_mut_ptr(),
                boost_highlights,
            )
        };
        ok.then_some(()).ok_or_else(|| {
            Error::Engine(format!(
                "cannot scale {region:?} of a {width} x {height} copy"
            ))
        })
    }

    pub fn noise(&self) -> Noise {
        let mut v = [0.0f32; 2];
        unsafe { (self.api.native.rb_noise_level)(self.handle, v.as_mut_ptr()) };
        Noise {
            luma: v[0],
            chroma: v[1],
        }
    }

    /// Blemish candidates on skin, most obvious first. [face_diameter] is in full-resolution pixels.
    pub fn detect_blemishes(&self, skin: SkinMask<'_>, face_diameter: f32) -> Result<Vec<Spot>> {
        let (data, w, h) = skin.parts()?;
        let mut count = 0;
        unsafe {
            let values = (self.api.native.rb_detect_blemishes)(
                self.handle,
                data,
                w,
                h,
                face_diameter,
                &mut count,
            );
            let spots = borrowed(values, count)
                .as_chunks::<4>()
                .0
                .iter()
                .map(|v| Spot {
                    x: v[0],
                    y: v[1],
                    radius: v[2],
                    score: v[3],
                })
                .collect();
            if !values.is_null() {
                (self.api.native.rb_free_floats)(values);
            }
            Ok(spots)
        }
    }

    /// Makes the healed pixels match exactly [spots] followed by [strokes]: what an earlier call healed and isn't in the
    /// lists any more is put back. [skin] helps the engine choose sources on skin.
    pub fn sync_heal(
        &mut self,
        spots: &[Spot],
        strokes: &[HealStroke],
        skin: Option<SkinMask<'_>>,
    ) -> Result<HealResult> {
        let (skin, skin_w, skin_h) = match skin {
            Some(mask) => mask.parts()?,
            None => (ptr::null(), 0, 0),
        };
        let spots: Vec<f32> = spots
            .iter()
            .flat_map(|s| [s.x, s.y, s.radius, s.score])
            .collect();
        let packed = pack_strokes(strokes)?;
        let mut dirty = [0i32; 4];
        let mut sources = vec![0.0f32; strokes.len() * 2];
        let written = unsafe {
            (self.api.native.rb_sync_heal)(
                self.handle,
                spots.as_ptr(),
                spots.len(),
                packed.as_ptr(),
                packed.len(),
                skin,
                skin_w,
                skin_h,
                dirty.as_mut_ptr(),
                sources.as_mut_ptr(),
                sources.len(),
            )
        };
        // The C API answers 0 when it failed; every stroke has a source otherwise.
        if written != sources.len() {
            return Err(Error::Engine("healing failed".into()));
        }
        Ok(HealResult {
            dirty: (dirty[2] > 0 && dirty[3] > 0).then(|| Rect {
                x: dirty[0] as usize,
                y: dirty[1] as usize,
                width: dirty[2] as usize,
                height: dirty[3] as usize,
            }),
            sources: sources.as_chunks::<2>().0.to_vec(),
        })
    }
}

impl Drop for RawImage {
    fn drop(&mut self) {
        unsafe { (self.api.native.rb_close)(self.handle) }
    }
}

impl<'a> SkinMask<'a> {
    fn parts(&self) -> Result<(*const f32, c_int, c_int)> {
        if self.width < 2 || self.height < 2 {
            return Err(Error::Invalid("skin mask smaller than 2 x 2".into()));
        }
        let wanted = self.width.checked_mul(self.height);
        check_len(self.data.len(), wanted.unwrap_or(usize::MAX))?;
        Ok((self.data.as_ptr(), int(self.width)?, int(self.height)?))
    }
}

/// The layout of `rawboy::unpackPolyStrokes`: eight numbers, then the points.
fn pack_strokes(strokes: &[HealStroke]) -> Result<Vec<f32>> {
    let mut out = Vec::new();
    for s in strokes {
        // The engine stops reading at a stroke without points, and the count travels as a float (exact to 2^24).
        if s.points.is_empty() || s.points.len() > 1 << 24 {
            return Err(Error::Invalid(format!(
                "a stroke with {} points",
                s.points.len()
            )));
        }
        let [source_x, source_y] = s.source.unwrap_or_default();
        out.extend([
            s.points.len() as f32,
            s.radius,
            if s.source.is_some() { 1.0 } else { 0.0 },
            source_x,
            source_y,
            s.feather,
            s.opacity,
            s.mode as u8 as f32,
        ]);
        out.extend(s.points.iter().flatten());
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stroke() -> HealStroke {
        HealStroke {
            points: vec![[10.0, 20.0], [30.0, 40.0]],
            radius: 5.0,
            source: Some([7.0, 8.0]),
            feather: 0.5,
            opacity: 0.75,
            mode: HealMode::Clone,
        }
    }

    #[test]
    fn strokes_are_laid_out_as_the_engine_reads_them() {
        let mut auto = stroke();
        auto.points.truncate(1);
        auto.source = None;
        auto.mode = HealMode::Relief;
        let packed = pack_strokes(&[stroke(), auto.clone()]).unwrap();
        assert_eq!(
            packed,
            [
                2.0, 5.0, 1.0, 7.0, 8.0, 0.5, 0.75, 1.0, 10.0, 20.0, 30.0, 40.0, //
                1.0, 5.0, 0.0, 0.0, 0.0, 0.5, 0.75, 3.0, 10.0, 20.0,
            ]
        );
        assert_eq!(HealStroke::unpack(&packed).unwrap(), [stroke(), auto]);
    }

    #[test]
    fn strokes_cut_short_are_refused() {
        let packed = pack_strokes(&[stroke()]).unwrap();
        assert_eq!(HealStroke::unpack(&[]).unwrap(), []);
        for len in [1, 7, 8, packed.len() - 1] {
            assert!(HealStroke::unpack(&packed[..len]).is_err(), "{len}");
        }
        let mut endless = packed;
        endless[0] = f32::INFINITY;
        assert!(HealStroke::unpack(&endless).is_err());
    }

    #[test]
    fn a_stroke_without_points_is_refused() {
        let mut empty = stroke();
        empty.points.clear();
        assert!(matches!(pack_strokes(&[empty]), Err(Error::Invalid(_))));
    }

    #[test]
    fn a_skin_mask_must_match_its_size() {
        let mask = |data, width, height| SkinMask {
            data,
            width,
            height,
        };
        assert!(mask(&[0.0; 6], 3, 2).parts().is_ok());
        assert!(mask(&[0.0; 5], 3, 2).parts().is_err());
        assert!(mask(&[0.0; 3], 3, 1).parts().is_err());
    }
}
