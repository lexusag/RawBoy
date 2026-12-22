use std::fs::File;
use std::io::{BufWriter, Seek, SeekFrom, Write};
use std::num::NonZero;
use std::path::Path;
use std::thread;

use crate::engine::NewFile;
use crate::error::{Error, Result};

/// Writes a TIFF's picture as LZW strips with the horizontal differencing predictor, several at a time: the same bytes as
/// `TiffWriter.ts`. The header in front, which needs the strips' sizes, is the caller's (`tiffHeader` there). Dropped before
/// [`TiffWriter::finish`], or when that fails, it removes the file.
pub struct TiffWriter {
    /// Before `file`: Windows can't remove an open one.
    out: BufWriter<File>,
    file: NewFile,
    bits: u8,
    row_len: usize,
    strip_len: usize,
    rows_left: usize,
    header_len: usize,
    /// Samples of a strip that isn't whole yet.
    rest: Vec<u16>,
}

impl TiffWriter {
    /// Starts the file at [path], which must not exist yet, leaving [header_len] bytes free in front. [bits]: 8 or 16.
    pub fn create(
        path: &Path,
        (width, height): (usize, usize),
        bits: u8,
        rows_per_strip: usize,
        header_len: usize,
    ) -> Result<TiffWriter> {
        // Classic TIFF has 32-bit offsets.
        let too_large = || {
            let bytes = width
                .checked_mul(height)?
                .checked_mul(3 * usize::from(bits / 8))?;
            (bytes < i32::MAX as usize && rows_per_strip <= height).then_some(())
        };
        if width == 0 || height == 0 || rows_per_strip == 0 || !matches!(bits, 8 | 16) {
            return Err(Error::Invalid(format!(
                "cannot write a {width} x {height} TIFF of {bits} bits"
            )));
        }
        too_large().ok_or_else(|| Error::Invalid("Image too large for classic TIFF".into()))?;
        let (file, _) = NewFile::create(path)?;
        let mut out = File::options().write(true).open(path)?;
        out.seek(SeekFrom::Start(header_len as u64))?;
        Ok(TiffWriter {
            out: BufWriter::with_capacity(1 << 20, out),
            file,
            bits,
            row_len: width * 3,
            strip_len: width * 3 * rows_per_strip,
            rows_left: height,
            header_len,
            rest: Vec::new(),
        })
    }

    /// Appends whole rows of interleaved, display-encoded RGB (0..65535). Returns the sizes of the strips written now.
    pub fn write_rows(&mut self, samples: &[u16]) -> Result<Vec<u32>> {
        let rows = samples.len() / self.row_len;
        if !samples.len().is_multiple_of(self.row_len) || rows > self.rows_left {
            return Err(Error::Invalid(format!(
                "{} samples are not whole rows of {}, or more than the {} still missing",
                samples.len(),
                self.row_len,
                self.rows_left
            )));
        }
        self.rows_left -= rows;
        // The strip begun last time first; the others are encoded where they are.
        let missing = (self.strip_len - self.rest.len()) % self.strip_len;
        let (first, others) = samples.split_at(missing.min(samples.len()));
        self.rest.extend_from_slice(first);
        let whole = if self.rows_left == 0 {
            others.len()
        } else {
            others.len() - others.len() % self.strip_len
        };
        let (whole, left) = others.split_at(whole);
        let mut strips: Vec<&[u16]> = Vec::new();
        let ready = self.rest.len() == self.strip_len || self.rows_left == 0;
        if ready && !self.rest.is_empty() {
            strips.push(&self.rest);
        }
        strips.extend(whole.chunks(self.strip_len));
        let encoded = encode_all(&strips, self.row_len, self.bits);
        let mut sizes = Vec::with_capacity(encoded.len());
        for strip in &encoded {
            self.out.write_all(strip)?;
            sizes.push(strip.len() as u32);
        }
        if ready {
            self.rest.clear();
        }
        self.rest.extend_from_slice(left);
        Ok(sizes)
    }

    /// Completes the file with its [header]. Every row must have been written.
    pub fn finish(self, header: &[u8]) -> Result<()> {
        if self.rows_left > 0 {
            return Err(Error::Invalid(format!("{} rows missing", self.rows_left)));
        }
        if header.len() != self.header_len {
            return Err(Error::Invalid(format!(
                "a header of {} bytes, not {}",
                header.len(),
                self.header_len
            )));
        }
        let TiffWriter { mut out, file, .. } = self;
        // Seeking writes what is buffered first.
        let written = out
            .rewind()
            .and_then(|()| out.write_all(header))
            .and_then(|()| out.flush());
        drop(out);
        written?;
        file.keep();
        Ok(())
    }
}

impl From<std::io::Error> for Error {
    fn from(e: std::io::Error) -> Self {
        Error::Io(e.to_string())
    }
}

/// Every strip encoded, on all cores.
fn encode_all(strips: &[&[u16]], row_len: usize, bits: u8) -> Vec<Vec<u8>> {
    let threads = thread::available_parallelism().map_or(1, NonZero::get);
    let share = strips.len().div_ceil(threads).max(1);
    let encode = |strips: &[&[u16]]| {
        let mut lzw = Lzw::new();
        strips
            .iter()
            .map(|s| lzw.encode(&differences(s, row_len, bits)))
            .collect::<Vec<_>>()
    };
    if strips.len() <= 1 {
        return encode(strips);
    }
    thread::scope(|scope| {
        let parts: Vec<_> = strips
            .chunks(share)
            .map(|part| scope.spawn(|| encode(part)))
            .collect();
        parts
            .into_iter()
            .flat_map(|p| p.join().expect("encoding a strip"))
            .collect()
    })
}

/// The file's samples, each less the one of the pixel to the left (the predictor), little endian.
fn differences(samples: &[u16], row_len: usize, bits: u8) -> Vec<u8> {
    let mut out = Vec::with_capacity(samples.len() * usize::from(bits / 8));
    for row in samples.chunks(row_len) {
        if bits == 16 {
            let mut left = [0u16; 3];
            for pixel in row.as_chunks::<3>().0 {
                for (v, l) in pixel.iter().zip(&mut left) {
                    out.extend_from_slice(&v.wrapping_sub(*l).to_le_bytes());
                    *l = *v;
                }
            }
        } else {
            let mut left = [0u8; 3];
            for pixel in row.as_chunks::<3>().0 {
                for (v, l) in pixel.iter().zip(&mut left) {
                    let v = ((u32::from(*v) * 255 + 32767) / 65535) as u8;
                    out.push(v.wrapping_sub(*l));
                    *l = v;
                }
            }
        }
    }
    out
}

const CLEAR: u32 = 256;
const EOI: u32 = 257;
const FIRST_CODE: u32 = 258;
/// libtiff resets the table when the next free code would be 4094.
const TABLE_FULL: u32 = 4094;
const HASH_BITS: u32 = 13;
const EMPTY: u32 = u32::MAX;

/// TIFF's LZW (codes of 9 to 12 bits, highest bit first, "early change" as libtiff writes it), one strip at a time.
struct Lzw {
    /// A hash of (prefix code, next byte) → code.
    table: Vec<(u32, u32)>,
    out: Vec<u8>,
    bits: u32,
    bit_count: u32,
}

impl Lzw {
    fn new() -> Self {
        Lzw {
            table: vec![(EMPTY, 0); 1 << HASH_BITS],
            out: Vec::new(),
            bits: 0,
            bit_count: 0,
        }
    }

    fn encode(&mut self, bytes: &[u8]) -> Vec<u8> {
        self.out = Vec::with_capacity(bytes.len() + bytes.len() / 4);
        (self.bits, self.bit_count) = (0, 0);
        self.table.fill((EMPTY, 0));
        let mut width = 9;
        let mut next = FIRST_CODE;
        self.put(CLEAR, width);
        let mut bytes = bytes.iter();
        if let Some(&first) = bytes.next() {
            let mut code = u32::from(first);
            for &byte in bytes {
                let key = code << 8 | u32::from(byte);
                let mut at = (key.wrapping_mul(0x9e37_79b1) >> (32 - HASH_BITS)) as usize;
                while self.table[at].0 != key && self.table[at].0 != EMPTY {
                    at = (at + 1) % self.table.len();
                }
                if self.table[at].0 == key {
                    code = self.table[at].1;
                    continue;
                }
                self.put(code, width);
                self.table[at] = (key, next);
                next += 1;
                if next == TABLE_FULL {
                    self.put(CLEAR, width);
                    self.table.fill((EMPTY, 0));
                    next = FIRST_CODE;
                    width = 9;
                } else if next > (1 << width) - 1 {
                    width += 1;
                }
                code = u32::from(byte);
            }
            self.put(code, width);
            // The decoder adds one more entry on reading that code, which may widen the last one.
            next += 1;
            if next == TABLE_FULL {
                self.put(CLEAR, width);
                width = 9;
            } else if next > (1 << width) - 1 {
                width += 1;
            }
        }
        self.put(EOI, width);
        if self.bit_count > 0 {
            self.out.push((self.bits << (8 - self.bit_count)) as u8);
        }
        std::mem::take(&mut self.out)
    }

    fn put(&mut self, code: u32, width: u32) {
        self.bits = self.bits << width | code;
        self.bit_count += width;
        while self.bit_count >= 8 {
            self.bit_count -= 8;
            self.out.push((self.bits >> self.bit_count) as u8);
        }
        self.bits &= (1 << self.bit_count) - 1;
    }
}
