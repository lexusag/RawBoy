//! The TIFF writer needs no DLLs.

use rawboy_native::{Error, TiffWriter};

const WIDTH: usize = 700;
const HEIGHT: usize = 333;
const HEADER: [u8; 10] = *b"the header";

/// The bytes are the ones `TiffWriter.ts` writes: web/src/engine/__tests__/tiff.test.ts has the same picture and numbers.
#[test]
fn writes_what_the_page_would() {
    let picture: Vec<u16> = (0..WIDTH * HEIGHT * 3)
        .map(|i| ((i * 977) ^ (i >> 5)) as u16)
        .collect();
    let expected: [(u8, usize, &[u32], u32); 2] = [
        (8, 124, &[108247, 121995, 80179], 3636428142),
        (
            16,
            62,
            &[169830, 191452, 203754, 188469, 188559, 75000],
            3536116895,
        ),
    ];
    let folder = tempdir("whole");
    for (bits, rows_per_strip, sizes, hash) in expected {
        // Bands that end inside a strip, at its end and after several.
        for bands in [&[HEIGHT][..], &[1, 61, 62, 100, 109], &[200, 133]] {
            let path = folder.join(format!("{bits}-{}.tif", bands.len()));
            let size = (WIDTH, HEIGHT);
            let mut tiff =
                TiffWriter::create(&path, size, bits, rows_per_strip, HEADER.len()).unwrap();
            let mut rest = &picture[..];
            let mut written = Vec::new();
            for rows in bands {
                let (band, others) = rest.split_at(rows * WIDTH * 3);
                written.extend(tiff.write_rows(band).unwrap());
                rest = others;
            }
            tiff.finish(&HEADER).unwrap();
            assert_eq!(written, sizes, "{bits} bits in {bands:?}");
            let file = std::fs::read(&path).unwrap();
            let (header, strips) = file.split_at(HEADER.len());
            assert_eq!(header, HEADER);
            let found = strips.iter().fold(0x811c9dc5u32, |sum, b| {
                (sum ^ u32::from(*b)).wrapping_mul(0x01000193)
            });
            assert_eq!(found, hash, "{bits} bits in {bands:?}");
        }
    }
    std::fs::remove_dir_all(folder).unwrap();
}

#[test]
fn an_unfinished_tiff_is_removed() {
    let folder = tempdir("unfinished");
    let create = |name: &str| TiffWriter::create(&folder.join(name), (4, 4), 16, 4, HEADER.len());
    drop(create("dropped.tif").unwrap());
    let mut tiff = create("short.tif").unwrap();
    assert!(tiff.write_rows(&[0; 5]).is_err(), "not a whole row");
    assert!(tiff.write_rows(&[0; 60]).is_err(), "too many rows");
    tiff.write_rows(&[0; 36]).unwrap();
    assert!(tiff.finish(&HEADER).is_err(), "a row is missing");
    let mut tiff = create("header.tif").unwrap();
    tiff.write_rows(&[0; 48]).unwrap();
    assert!(tiff.finish(&HEADER[1..]).is_err(), "not the header planned");
    assert_eq!(std::fs::read_dir(&folder).unwrap().count(), 0);

    std::fs::write(folder.join("there.tif"), "mine").unwrap();
    assert!(matches!(create("there.tif"), Err(Error::Io(_))));
    assert_eq!(std::fs::read(folder.join("there.tif")).unwrap(), b"mine");
    std::fs::remove_dir_all(folder).unwrap();
}

fn tempdir(name: &str) -> std::path::PathBuf {
    let folder = std::env::temp_dir().join(format!("rawboy-tiff-{name}-{}", std::process::id()));
    std::fs::create_dir_all(&folder).unwrap();
    folder
}
