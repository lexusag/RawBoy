use half::f16;
use half::slice::{HalfBitsSliceExt, HalfFloatSliceExt};

use crate::{Error, Result};

/// The network's input is a square of this side.
pub const TILE: usize = 512;
/// Pixels thrown away at a tile's inner edges, then a linear cross-fade to the neighbour.
const BORDER: usize = 64;
const RAMP: usize = 32;
const OVERLAP: usize = 2 * BORDER + RAMP;
/// The network answers in a scale of its own, per channel.
const OUT_SCALE: [f64; 3] = [-3.15272e9, -3.16258e9, -3.18667e9];
const OUT_BIAS: [f64; 3] = [-2.93917e5, -2.67516e5, -1.36206e5];

/// Evenly spaced starts of tiles that cover [0, size) and overlap by [`OVERLAP`] or more.
fn tile_starts(size: usize) -> Vec<usize> {
    if size <= TILE {
        return vec![0];
    }
    let count = (size - OVERLAP).div_ceil(TILE - OVERLAP).max(1) + 1;
    let span = (size - TILE) as f64;
    (0..count)
        .map(|i| (i as f64 * span / (count - 1) as f64 + 0.5).floor() as usize)
        .collect()
}

/// How many tiles [`denoise`] takes for an image.
pub fn tiles(width: usize, height: usize) -> usize {
    tile_starts(width).len() * tile_starts(height).len()
}

/// Weights across a tile: 0, then rising, at an edge with a neighbour; 1 up to the image's own edges.
fn tile_weights(length: usize, before: bool, after: bool) -> Vec<f32> {
    let rise =
        |inside: usize| ((inside as f64 - BORDER as f64 + 0.5) / RAMP as f64).clamp(0.0, 1.0);
    (0..length)
        .map(|i| {
            let left = if before { rise(i) } else { 1.0 };
            let right = if after { rise(length - 1 - i) } else { 1.0 };
            left.min(right) as f32
        })
        .collect()
}

/// [i] mirrored at the ends of [0, size).
fn reflect(i: usize, size: usize) -> usize {
    if size <= 1 {
        return 0;
    }
    let i = i % (2 * size - 2);
    i.min(2 * size - 2 - i)
}

/// Denoises [pixels], linear Rec.2020 RGB half floats, tile by tile. [run] is the network: planar RGB of a [`TILE`]² square in, its
/// answer in the same layout out. [progress] hears of each finished tile, and stops the work by returning false.
pub fn denoise(
    pixels: &[u16],
    width: usize,
    height: usize,
    mut run: impl FnMut(&[f32]) -> Result<Vec<f32>>,
    mut progress: impl FnMut(usize) -> bool,
) -> Result<Vec<u16>> {
    let samples = width.checked_mul(height).and_then(|n| n.checked_mul(3));
    if samples != Some(pixels.len()) || pixels.is_empty() {
        return Err(Error::Invalid(format!(
            "{} samples are not {width}x{height} pixels",
            pixels.len()
        )));
    }
    let mut source = vec![0f32; pixels.len()];
    pixels
        .reinterpret_cast::<f16>()
        .convert_to_f32_slice(&mut source);
    for v in &mut source {
        if !(v.is_finite() && *v > 0.0) {
            *v = 0.0;
        }
    }
    // The sums are rounded to 32 bits after each tile, as the web's are.
    let mut sum = vec![0f32; pixels.len()];
    let mut weight = vec![0f32; width * height];
    let mut input = vec![0f32; 3 * TILE * TILE];
    let (xs, ys) = (tile_starts(width), tile_starts(height));
    let mut done = 0;
    for (iy, &y0) in ys.iter().enumerate() {
        let rows = TILE.min(height - y0);
        let wy = tile_weights(rows, iy > 0, iy + 1 < ys.len());
        for (ix, &x0) in xs.iter().enumerate() {
            let columns = TILE.min(width - x0);
            let wx = tile_weights(columns, ix > 0, ix + 1 < xs.len());
            fill(&mut input, &source, width, (x0, y0), (columns, rows));
            let output = run(&input)?;
            if output.len() != input.len() {
                return Err(Error::Model(format!("it answered {} values", output.len())));
            }
            for (ty, &wy) in wy.iter().enumerate().filter(|(_, &w)| w > 0.0) {
                let row = (y0 + ty) * width + x0;
                for (tx, &wx) in wx.iter().enumerate().filter(|(_, &w)| w > 0.0) {
                    let w = f64::from(wy) * f64::from(wx);
                    let to = row + tx;
                    for c in 0..3 {
                        let out = f64::from(output[(c * TILE + ty) * TILE + tx]);
                        let v = &mut sum[to * 3 + c];
                        *v = (f64::from(*v) + (out - OUT_BIAS[c]) / OUT_SCALE[c] * w) as f32;
                    }
                    weight[to] = (f64::from(weight[to]) + w) as f32;
                }
            }
            done += 1;
            if !progress(done) {
                return Err(Error::Cancelled);
            }
        }
    }
    for (rgb, &w) in sum.as_chunks_mut::<3>().0.iter_mut().zip(&weight) {
        let scale = 1.0 / f64::from(w);
        for v in rgb {
            *v = (f64::from(*v) * scale).clamp(0.0, 65504.0) as f32;
        }
    }
    let mut result = vec![0u16; pixels.len()];
    result
        .reinterpret_cast_mut::<f16>()
        .convert_from_f32_slice(&sum);
    Ok(result)
}

/// The tile of [size] at [start] of [source], as planes; what a small image leaves of the square mirrors it.
fn fill(
    input: &mut [f32],
    source: &[f32],
    width: usize,
    start: (usize, usize),
    size: (usize, usize),
) {
    let columns: Vec<usize> = (0..TILE)
        .map(|x| (start.0 + reflect(x, size.0)) * 3)
        .collect();
    for ty in 0..TILE {
        let row = &source[(start.1 + reflect(ty, size.1)) * width * 3..][..width * 3];
        for c in 0..3 {
            let plane = &mut input[(c * TILE + ty) * TILE..][..TILE];
            for (to, &x) in plane.iter_mut().zip(&columns) {
                *to = row[x + c];
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Stands in for the network: a 5x5 box blur, in the network's scale.
    fn blur(input: &[f32]) -> Result<Vec<f32>> {
        let mut out = vec![0f32; input.len()];
        for c in 0..3 {
            let plane = &input[c * TILE * TILE..][..TILE * TILE];
            for y in 0..TILE {
                for x in 0..TILE {
                    let (mut sum, mut count) = (0.0, 0.0);
                    for yy in y.saturating_sub(2)..(y + 3).min(TILE) {
                        for xx in x.saturating_sub(2)..(x + 3).min(TILE) {
                            sum += f64::from(plane[yy * TILE + xx]);
                            count += 1.0;
                        }
                    }
                    out[(c * TILE + y) * TILE + x] =
                        (sum / count * OUT_SCALE[c] + OUT_BIAS[c]) as f32;
                }
            }
        }
        Ok(out)
    }

    fn noise(width: usize, height: usize) -> Vec<u16> {
        let mut seed = 7u32;
        (0..width * height * 3)
            .map(|i| {
                seed = seed.wrapping_mul(1103515245).wrapping_add(12345);
                let v = 0.05 + 0.1 * (i % 3) as f32 + seed as f32 / 2f32.powi(32) * 0.02;
                f16::from_f32(v).to_bits()
            })
            .collect()
    }

    fn cut(image: &[u16], width: usize, x: usize, y: usize, w: usize, h: usize) -> Vec<u16> {
        (y..y + h)
            .flat_map(|r| &image[(r * width + x) * 3..][..w * 3])
            .copied()
            .collect()
    }

    #[test]
    fn tiles_cover_the_image_and_overlap() {
        assert_eq!(tile_starts(400), [0]);
        assert_eq!(tile_starts(512), [0]);
        for size in [513, 1000, 1365, 2048, 2560] {
            let starts = tile_starts(size);
            assert_eq!(starts[0], 0);
            assert_eq!(starts.last().unwrap() + TILE, size);
            assert!(starts.windows(2).all(|s| s[0] + TILE - s[1] >= OVERLAP));
        }
    }

    /// What `tileStarts` gives.
    #[test]
    fn tiles_start_where_the_webs_do() {
        assert_eq!(tile_starts(513), [0, 1, 1]);
        assert_eq!(tile_starts(1300), [0, 197, 394, 591, 788]);
        assert_eq!(
            tile_starts(2560),
            [0, 293, 585, 878, 1170, 1463, 1755, 2048]
        );
    }

    #[test]
    fn weights_drop_inner_borders_and_keep_the_images_edges() {
        let inner = tile_weights(TILE, true, true);
        assert_eq!(
            (inner[0], inner[63], inner[96], inner[511]),
            (0.0, 0.0, 1.0, 0.0)
        );
        assert!(inner[64] > 0.0);
        let edge = tile_weights(TILE, false, false);
        assert_eq!((edge[0], edge[511]), (1.0, 1.0));
    }

    #[test]
    fn reflects_even_in_small_images() {
        assert_eq!(reflect(5, 1), 0);
        assert_eq!([4, 5, 6, 7, 8].map(|i| reflect(i, 4)), [2, 1, 0, 1, 2]);
    }

    #[test]
    fn undoes_the_networks_scale() {
        let flat = vec![f16::from_f32(0.18).to_bits(); 64 * 48 * 3];
        for v in denoise(&flat, 64, 48, blur, |_| true).unwrap() {
            assert!((f16::from_bits(v).to_f32() - 0.18).abs() < 5e-4);
        }
    }

    /// An export tile fetched with its margin has to look like the same part of the whole image.
    #[test]
    fn gives_a_region_with_its_margin_the_whole_images_pixels() {
        const MARGIN: usize = 96;
        let (width, height) = (1300, 900);
        let image = noise(width, height);
        let whole = denoise(&image, width, height, blur, |_| true).unwrap();
        let (x, y, w, h) = (410, 230, 600, 400);
        let (sw, sh) = (w + 2 * MARGIN, h + 2 * MARGIN);
        let part = cut(&image, width, x - MARGIN, y - MARGIN, sw, sh);
        let part = denoise(&part, sw, sh, blur, |_| true).unwrap();
        let inside = cut(&part, sw, MARGIN, MARGIN, w, h);
        for (a, b) in inside.iter().zip(cut(&whole, width, x, y, w, h)) {
            assert!(a.abs_diff(b) <= 1, "{a} {b}");
        }
    }

    #[test]
    fn makes_nothing_of_what_is_no_colour() {
        let bad = [f16::NAN, f16::INFINITY, f16::NEG_ONE].map(f16::to_bits);
        let out = denoise(&bad.repeat(16), 4, 4, blur, |_| true).unwrap();
        assert!(out.iter().all(|&v| f16::from_bits(v).to_f32() < 1e-3));
    }

    #[test]
    fn tells_of_each_tile_and_can_be_stopped() {
        let image = noise(900, 600);
        let total = tiles(900, 600);
        let mut heard = vec![];
        denoise(
            &image,
            900,
            600,
            |i| Ok(i.to_vec()),
            |n| {
                heard.push(n);
                true
            },
        )
        .unwrap();
        assert_eq!(heard, (1..=total).collect::<Vec<_>>());
        let stopped = denoise(&image, 900, 600, |i| Ok(i.to_vec()), |n| n < 2);
        assert_eq!(stopped, Err(Error::Cancelled));
    }

    #[test]
    fn refuses_a_size_that_does_not_fit() {
        for (w, h) in [(4, 5), (0, 0), (usize::MAX, 2)] {
            let samples = if w == 0 { 0 } else { 48 };
            let refused = denoise(&vec![0; samples], w, h, blur, |_| true);
            assert!(matches!(refused, Err(Error::Invalid(_))));
        }
    }
}
