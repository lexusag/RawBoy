//! The wrapper against the real DLLs, on photos made here. Ignored by default because the DLLs have to be built first:
//! `RAWBOY_NATIVE_DIR=<folder with both> cargo test -- --include-ignored`.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

use rawboy_native::{
    CancelToken, Engine, Error, HealMode, HealStroke, OpenOptions, PackMode, PackOptions, RawImage,
    Rect, SkinMask, Spot,
};

const WIDTH: usize = 640;
const HEIGHT: usize = 480;
/// A dark spot to heal.
const SPOT: (usize, usize) = (320, 240);

fn engine() -> Engine {
    let dir = std::env::var_os("RAWBOY_NATIVE_DIR")
        .expect("RAWBOY_NATIVE_DIR: the folder with the engine's DLLs");
    Engine::load(Path::new(&dir)).expect("the engine loads")
}

/// A folder of its own per test, with letters no single Windows code page has together.
struct Folder(PathBuf);

impl Folder {
    fn new() -> Folder {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let dir = std::env::temp_dir().join(format!(
            "rawboy-native Київ é 写真 {}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        std::fs::create_dir_all(&dir).unwrap();
        Folder(dir)
    }

    fn names(&self) -> Vec<String> {
        std::fs::read_dir(&self.0)
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect()
    }
}

impl Drop for Folder {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// A TIFF value: its type, how many, and the bytes.
type Value = (u16, u32, Vec<u8>);

/// A grey wall with noise and one dark spot, as an uncompressed 16-bit RGGB DNG.
fn bayer_dng() -> Vec<u8> {
    let mut seed = 1u32;
    let mut noise = || {
        seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
        (seed >> 24) as i32 - 128
    };
    let mut pixels = Vec::with_capacity(WIDTH * HEIGHT * 2);
    for y in 0..HEIGHT {
        for x in 0..WIDTH {
            let (dx, dy) = (x as i32 - SPOT.0 as i32, y as i32 - SPOT.1 as i32);
            let light = if dx * dx + dy * dy < 36 { 1500 } else { 5000 };
            pixels.extend(((light + noise()) as u16).to_le_bytes());
        }
    }

    fn short(v: u16) -> Value {
        (3, 1, v.to_le_bytes().to_vec())
    }
    fn long(v: usize) -> Value {
        (4, 1, (v as u32).to_le_bytes().to_vec())
    }
    fn ascii(s: &str) -> Value {
        (2, s.len() as u32 + 1, [s.as_bytes(), &[0]].concat())
    }
    fn rationals(kind: u16, values: &[u32]) -> Value {
        let bytes = values
            .iter()
            .flat_map(|v| [v.to_le_bytes(), 1u32.to_le_bytes()].concat());
        (kind, values.len() as u32, bytes.collect())
    }
    let tags: Vec<(u16, Value)> = vec![
        (254, long(0)),
        (256, long(WIDTH)),
        (257, long(HEIGHT)),
        (258, short(16)),
        (259, short(1)),
        (262, short(32803)),
        (271, ascii("RawBoy")),
        (272, ascii("Fixture")),
        (273, long(0)), // where the pixels start: filled in below
        (274, short(1)),
        (277, short(1)),
        (278, long(HEIGHT)),
        (279, long(pixels.len())),
        (284, short(1)),
        (33421, (3, 2, vec![2, 0, 2, 0])),
        (33422, (1, 4, vec![0, 1, 1, 2])),
        (50706, (1, 4, vec![1, 4, 0, 0])),
        (50707, (1, 4, vec![1, 1, 0, 0])),
        (50708, ascii("RawBoy Fixture")),
        (50714, short(512)),
        (50717, long(16383)),
        (50721, rationals(10, &[1, 0, 0, 0, 1, 0, 0, 0, 1])),
        (50728, rationals(5, &[1, 1, 1])),
        (50778, short(21)),
    ];
    let values_at = 8 + 2 + tags.len() * 12 + 4;
    let values_len: usize = tags
        .iter()
        .map(|(_, (_, _, v))| {
            if v.len() > 4 {
                v.len().next_multiple_of(2)
            } else {
                0
            }
        })
        .sum();
    let pixels_at = values_at + values_len;

    let mut out = b"II\x2a\0\x08\0\0\0".to_vec();
    let mut values = Vec::new();
    out.extend((tags.len() as u16).to_le_bytes());
    for (tag, (kind, count, value)) in &tags {
        out.extend(tag.to_le_bytes());
        out.extend(kind.to_le_bytes());
        out.extend(count.to_le_bytes());
        if *tag == 273 {
            out.extend((pixels_at as u32).to_le_bytes());
        } else if value.len() > 4 {
            out.extend(((values_at + values.len()) as u32).to_le_bytes());
            values.extend(value);
            values.resize(values.len().next_multiple_of(2), 0);
        } else {
            let mut inline = value.clone();
            inline.resize(4, 0);
            out.extend(inline);
        }
    }
    out.extend([0; 4]);
    out.extend(values);
    assert_eq!(out.len(), pixels_at);
    out.extend(pixels);
    out
}

/// A half float's value (no infinities or NaN in an image).
fn value(half: u16) -> f32 {
    let (exponent, mantissa) = (i32::from(half >> 10 & 31), f32::from(half & 1023));
    if exponent == 0 {
        mantissa * 2f32.powi(-24)
    } else {
        (1.0 + mantissa / 1024.0) * 2f32.powi(exponent - 15)
    }
}

/// Mean green of the 5 x 5 pixels around a point.
fn green_at(image: &RawImage, (x, y): (usize, usize)) -> f32 {
    let mut tile = [0; 5 * 5 * 3];
    let rect = Rect {
        x: x - 2,
        y: y - 2,
        width: 5,
        height: 5,
    };
    image.copy_tile(rect, &mut tile).unwrap();
    tile.chunks(3).map(|p| value(p[1])).sum::<f32>() / 25.0
}

fn whole(image: &RawImage) -> Vec<u16> {
    let mut out = vec![0; WIDTH * HEIGHT * 3];
    let rect = Rect {
        x: 0,
        y: 0,
        width: WIDTH,
        height: HEIGHT,
    };
    image.copy_tile(rect, &mut out).unwrap();
    out
}

fn heal_the_spot() -> HealStroke {
    HealStroke {
        points: vec![[SPOT.0 as f32, SPOT.1 as f32]],
        radius: 14.0,
        source: None,
        feather: 0.5,
        opacity: 1.0,
        mode: HealMode::Heal,
    }
}

const PACK: PackOptions = PackOptions {
    mode: PackMode::SmallRaw,
    distance: 0.5,
    effort: 3,
    max_size: 320,
    preview_size: 256,
    lens_corrections: true,
    keep_gps: true,
    threads: 2,
};

#[test]
fn a_missing_engine_is_an_error() {
    let folder = Folder::new();
    assert!(matches!(Engine::load(&folder.0), Err(Error::Load(_))));
}

#[test]
fn a_broken_engine_is_an_error() {
    let folder = Folder::new();
    for name in ["rawboy_native", "rawboy_jpeg"] {
        let file = format!("{name}{}", std::env::consts::DLL_SUFFIX);
        std::fs::write(folder.0.join(file), "not a library").unwrap();
    }
    assert!(matches!(Engine::load(&folder.0), Err(Error::Load(_))));
}

#[test]
#[ignore = "needs the engine's DLLs (RAWBOY_NATIVE_DIR)"]
fn decodes_a_raw() {
    let image = engine().open(&bayer_dng()).unwrap();
    assert_eq!((image.width(), image.height()), (WIDTH, HEIGHT));
    assert!(!image.display_referred());
    assert!(image.decoder().starts_with("LibRaw"), "{}", image.decoder());
    let metadata = image.metadata();
    assert_eq!(metadata.make, "RawBoy");
    assert_eq!(metadata.model, "Fixture");
    assert_eq!(metadata.f_number, None);
    assert_eq!(metadata.gps, None);
    assert!(image.depth().is_none());
    assert!(image.lens_shading().is_empty());
    assert_eq!(image.lens_info()[1..3], [WIDTH as f64, HEIGHT as f64]);
    // (5000 - 512) of (16383 - 512).
    let wall = green_at(&image, (100, 100));
    assert!((wall - 0.283).abs() < 0.02, "{wall}");
}

#[test]
#[ignore = "needs the engine's DLLs (RAWBOY_NATIVE_DIR)"]
fn a_draft_is_half_the_photo() {
    let engine = engine();
    let options = OpenOptions {
        draft: true,
        ..Default::default()
    };
    let draft = engine.open_with(&bayer_dng(), options).unwrap();
    assert_eq!((draft.width(), draft.height()), (WIDTH / 2, HEIGHT / 2));
    assert_eq!((draft.full_width(), draft.full_height()), (WIDTH, HEIGHT));
    assert!(draft.noise().luma > 0.0);

    let full = engine.open(&bayer_dng()).unwrap();
    assert_eq!((full.full_width(), full.full_height()), (WIDTH, HEIGHT));
    let (wall, was) = (green_at(&draft, (50, 50)), green_at(&full, (100, 100)));
    assert!((wall / was - 1.0).abs() < 0.1, "{wall} {was}");

    let darker = OpenOptions {
        extra_black: 0.1,
        ..Default::default()
    };
    let darker = green_at(&engine.open_with(&bayer_dng(), darker).unwrap(), (100, 100));
    assert!(darker < was - 0.05, "{darker} {was}");
}

#[test]
#[ignore = "needs the engine's DLLs with the Adobe DNG SDK (RAWBOY_NATIVE_DIR)"]
fn decodes_jpeg_xl() {
    // 48 x 32, lossy, made with libjxl: red grows to the right, green down.
    let file = include_bytes!("../../../native/harness/preview.jxl");
    let engine = engine();
    let image = engine.decode_jxl(file).unwrap();
    assert_eq!((image.width(), image.height()), (48, 32));
    let at = |x: usize, y: usize| &image.rgba()[(y * 48 + x) * 4..][..4];
    assert!(
        at(40, 4)[0] > at(4, 4)[0] + 100,
        "{:?} {:?}",
        at(4, 4),
        at(40, 4)
    );
    assert!(
        at(4, 28)[1] > at(4, 4)[1] + 100,
        "{:?} {:?}",
        at(4, 4),
        at(4, 28)
    );
    assert_eq!(at(4, 4)[3], 255);
    assert!(engine.decode_jxl(&file[..file.len() / 2]).is_err());
    assert!(engine.decode_jxl(b"").is_err());
}

#[test]
#[ignore = "needs the engine's DLLs (RAWBOY_NATIVE_DIR)"]
fn refuses_what_is_not_a_photo() {
    let engine = engine();
    assert!(matches!(engine.open(b""), Err(Error::Engine(_))));
    match engine.open(b"not a photo at all, only some text") {
        Err(Error::Engine(message)) => {
            assert!(message.starts_with("Cannot decode file"), "{message}")
        }
        _ => panic!("opened text as a photo"),
    }
}

#[test]
#[ignore = "needs the engine's DLLs (RAWBOY_NATIVE_DIR)"]
fn checks_tiles_and_scales() {
    let image = engine().open(&bayer_dng()).unwrap();
    let rect = |x, y, width, height| Rect {
        x,
        y,
        width,
        height,
    };
    let outside = image.copy_tile(rect(WIDTH - 4, 0, 8, 8), &mut [0; 192]);
    assert!(matches!(outside, Err(Error::Invalid(_))));
    let wrong_buffer = image.copy_tile(rect(0, 0, 8, 8), &mut [0; 191]);
    assert!(matches!(wrong_buffer, Err(Error::Invalid(_))));

    let scaled = |region: Rect| {
        let mut out = vec![0; region.width * region.height * 3];
        image
            .downsample(64, 48, region, false, &mut out)
            .map(|()| out)
    };
    let small = scaled(rect(0, 0, 64, 48)).unwrap();
    let part = scaled(rect(10, 20, 8, 4)).unwrap();
    for (row, got) in part.chunks(8 * 3).enumerate() {
        let start = ((20 + row) * 64 + 10) * 3;
        assert_eq!(got, &small[start..start + 8 * 3]);
    }
    assert!(scaled(rect(60, 0, 8, 4)).is_err());
}

#[test]
#[ignore = "needs the engine's DLLs (RAWBOY_NATIVE_DIR)"]
fn measures_noise() {
    let noise = engine().open(&bayer_dng()).unwrap().noise();
    assert!(noise.luma > 0.0 && noise.luma < 0.1, "{noise:?}");
    assert!(noise.chroma > 0.0 && noise.chroma < 0.1, "{noise:?}");
}

#[test]
#[ignore = "needs the engine's DLLs (RAWBOY_NATIVE_DIR)"]
fn heals_a_stroke_and_puts_it_back() {
    let mut image = engine().open(&bayer_dng()).unwrap();
    let before = whole(&image);
    let (dark, wall) = (green_at(&image, SPOT), green_at(&image, (100, 100)));
    assert!(dark < wall * 0.4, "{dark} {wall}");

    let healed = image.sync_heal(&[], &[heal_the_spot()], None).unwrap();
    let dirty = healed.dirty.expect("something changed");
    assert!(
        dirty.x <= SPOT.0 && SPOT.0 < dirty.x + dirty.width,
        "{dirty:?}"
    );
    assert!(
        dirty.y <= SPOT.1 && SPOT.1 < dirty.y + dirty.height,
        "{dirty:?}"
    );
    assert_eq!(healed.sources.len(), 1);
    let now = green_at(&image, SPOT);
    assert!((now / wall - 1.0).abs() < 0.1, "{now} {wall}");

    let same = image.sync_heal(&[], &[heal_the_spot()], None).unwrap();
    assert_eq!(same.dirty, None);

    image.sync_heal(&[], &[], None).unwrap();
    assert!(whole(&image) == before, "the pixels are not back");
}

#[test]
#[ignore = "needs the engine's DLLs (RAWBOY_NATIVE_DIR)"]
fn heals_spots_with_a_skin_mask() {
    let mut image = engine().open(&bayer_dng()).unwrap();
    let data = vec![1.0; 64 * 48];
    let skin = SkinMask {
        data: &data,
        width: 64,
        height: 48,
    };
    image.detect_blemishes(skin, 300.0).unwrap();
    let spot = Spot {
        x: SPOT.0 as f32,
        y: SPOT.1 as f32,
        radius: 7.0,
        score: 1.0,
    };
    let healed = image.sync_heal(&[spot], &[], Some(skin)).unwrap();
    assert!(healed.dirty.is_some());
}

#[test]
#[ignore = "needs the engine's DLLs (RAWBOY_NATIVE_DIR)"]
fn writes_a_jpeg_the_engine_reads_back() {
    let engine = engine();
    let folder = Folder::new();
    let path = folder.0.join("фото.jpg");
    let mut writer = engine.jpeg_writer(&path, 64, 48, 95).unwrap();
    let row: Vec<u16> = (0..64u16).flat_map(|x| [x * 1000, 30000, 12000]).collect();
    writer.write_rows(&row.repeat(40)).unwrap();
    assert!(
        writer.write_rows(&row.repeat(9)).is_err(),
        "more rows than the picture has"
    );
    assert!(writer.write_rows(&row[1..]).is_err(), "not a whole row");
    writer.write_rows(&row.repeat(8)).unwrap();
    writer.finish().unwrap();
    assert_eq!(folder.names(), ["фото.jpg"]);

    let image = engine.open(&std::fs::read(&path).unwrap()).unwrap();
    assert_eq!((image.width(), image.height()), (64, 48));
    assert!(image.display_referred());
    assert!(matches!(
        engine.jpeg_writer(&path, 64, 48, 95),
        Err(Error::Io(_))
    ));
    assert_eq!(folder.names(), ["фото.jpg"]);
}

#[test]
#[ignore = "needs the engine's DLLs (RAWBOY_NATIVE_DIR)"]
fn a_jpeg_has_its_exif_after_the_header() {
    let engine = engine();
    let folder = Folder::new();
    let write = |name: &str, exif: Option<&[u8]>| {
        let path = folder.0.join(name);
        let mut writer = engine.jpeg_writer(&path, 64, 48, 95).unwrap();
        if let Some(exif) = exif {
            writer.write_exif(exif).unwrap();
        }
        writer.write_rows(&[20000; 64 * 48 * 3]).unwrap();
        writer.finish().unwrap();
        std::fs::read(path).unwrap()
    };
    let exif = b"Exif\0\0some";
    let (without, with) = (write("a.jpg", None), write("b.jpg", Some(exif)));
    // Behind SOI: the engine's JPEGs have no JFIF header.
    let marker = [&[0xff, 0xe1, 0, 12], &exif[..]].concat();
    assert_eq!(with, [&without[..2], &marker, &without[2..]].concat());

    let mut writer = engine
        .jpeg_writer(&folder.0.join("c.jpg"), 64, 48, 95)
        .unwrap();
    assert!(writer.write_exif(&[0; 65534]).is_err(), "too long");
}

#[test]
#[ignore = "needs the engine's DLLs (RAWBOY_NATIVE_DIR)"]
fn downscales_in_bands() {
    let engine = engine();
    // A ramp from left to right, twice as large as wanted.
    let row: Vec<u16> = (0..64u16).flat_map(|x| [x * 100, 500, 65535]).collect();
    let mut downscaler = engine.downscaler((64, 48), (32, 24)).unwrap();
    let mut out = Vec::new();
    for rows in [1, 20, 27] {
        out.extend(downscaler.push(&row.repeat(rows)).unwrap());
    }
    assert!(downscaler.push(&row).is_err(), "more rows than there are");
    out.extend(downscaler.finish().unwrap());
    let small: Vec<u16> = (0..32u16)
        .flat_map(|x| [x * 200 + 50, 500, 65535])
        .collect();
    assert_eq!(out, small.repeat(24));

    assert!(engine.downscaler((64, 48), (65, 48)).is_err());
    let unfinished = engine.downscaler((64, 48), (32, 24)).unwrap();
    assert!(unfinished.finish().is_err());
}

#[test]
#[ignore = "needs the engine's DLLs (RAWBOY_NATIVE_DIR)"]
fn an_unfinished_jpeg_is_removed() {
    let engine = engine();
    let folder = Folder::new();
    let writer = engine
        .jpeg_writer(&folder.0.join("dropped.jpg"), 64, 48, 95)
        .unwrap();
    drop(writer);
    let writer = engine
        .jpeg_writer(&folder.0.join("short.jpg"), 64, 48, 95)
        .unwrap();
    assert!(matches!(writer.finish(), Err(Error::Invalid(_))));
    assert!(folder.names().is_empty(), "{:?}", folder.names());
}

#[test]
#[ignore = "needs the engine's DLLs with the Adobe DNG SDK (RAWBOY_NATIVE_DIR)"]
fn packs_a_raw() {
    let engine = engine();
    assert!(engine.has_dng_sdk());
    let raw = bayer_dng();
    let info = engine.inspect_for_packing(&raw).unwrap();
    assert_eq!((info.width, info.height), (WIDTH, HEIGHT));
    assert!(info.dng && info.mosaic && info.bayer, "{info:?}");

    let folder = Folder::new();
    let path = folder.0.join("упаковка.dng");
    let last = AtomicU32::new(0);
    let progress = |f: f64| last.store((f * 1000.0) as u32, Ordering::Relaxed);
    let packed = engine
        .pack_to_file(&raw, &path, &PACK, &CancelToken::new(), &progress)
        .unwrap();
    assert_eq!(packed.mode_used, PackMode::SmallRaw);
    assert_eq!((packed.out_width, packed.out_height), (WIDTH, HEIGHT));
    assert_eq!(packed.preview, "rendered");
    assert!(last.load(Ordering::Relaxed) > 0, "no progress reported");
    assert_eq!(folder.names(), ["упаковка.dng"]);

    let bytes = std::fs::read(&path).unwrap();
    assert!(bytes.len() < raw.len(), "{} of {}", bytes.len(), raw.len());
    let again = engine.open(&bytes).unwrap();
    assert_eq!((again.width(), again.height()), (WIDTH, HEIGHT));
    let (wall, was) = (
        green_at(&again, (100, 100)),
        green_at(&engine.open(&raw).unwrap(), (100, 100)),
    );
    assert!((wall / was - 1.0).abs() < 0.1, "{wall} {was}");
}

#[test]
#[ignore = "needs the engine's DLLs with the Adobe DNG SDK (RAWBOY_NATIVE_DIR)"]
fn a_cancelled_pack_leaves_nothing() {
    let folder = Folder::new();
    let cancel = CancelToken::new();
    cancel.cancel();
    let result = engine().pack_to_file(
        &bayer_dng(),
        &folder.0.join("x.dng"),
        &PACK,
        &cancel,
        &|_| {},
    );
    assert_eq!(result, Err(Error::Cancelled));
    assert!(folder.names().is_empty(), "{:?}", folder.names());
}

#[test]
#[ignore = "needs the engine's DLLs with the Adobe DNG SDK (RAWBOY_NATIVE_DIR)"]
fn a_panic_while_reporting_progress_stays_out_of_the_engine() {
    let folder = Folder::new();
    let panics = |_| panic!("from the progress callback");
    let result = engine().pack_to_file(
        &bayer_dng(),
        &folder.0.join("x.dng"),
        &PACK,
        &CancelToken::new(),
        &panics,
    );
    assert!(result.is_ok(), "{result:?}");
}
