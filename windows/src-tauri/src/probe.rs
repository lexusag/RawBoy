//! Debug-only capability probe backend (Phase 0 / W0.2, never shipped).
//!
//! Compiled only when `--features probe` is passed. All file operations are restricted to
//! self-generated temporary fixture files under `std::env::temp_dir()/rawboy-probe`.

use serde::Serialize;
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::PathBuf;
use std::time::Instant;
use tauri::http::{header, Method, Request, Response, StatusCode};

pub const PREVIEW_COUNT: usize = 200;
pub const PREVIEW_SIZE: usize = 64 * 1024;
pub const SSD_BENCH_BYTES: usize = 64 * 1024 * 1024;
const MAX_SHARED_BUFFER_BYTES: usize = 512 * 1024 * 1024;

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FixtureInfo {
    pub preview_count: usize,
    pub preview_size: usize,
    pub ssd_bytes: usize,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ThroughputResult {
    pub bytes: usize,
    pub elapsed_ms: f64,
    pub mb_per_sec: f64,
    pub checksum: u64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharedBufferResult {
    pub supported: bool,
    pub size_bytes: usize,
    pub create_ms: f64,
    pub write_sample_ms: f64,
    pub post_ms: f64,
    pub note: String,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HostInfo {
    pub os: String,
    pub arch: String,
    pub exe_size_bytes: u64,
}

fn fixture_dir() -> PathBuf {
    std::env::temp_dir().join("rawboy-probe")
}

fn previews_path() -> PathBuf {
    fixture_dir().join("previews.bin")
}

fn ssd_path() -> PathBuf {
    fixture_dir().join("ssd.bin")
}

fn ensure_file_of_size(path: &PathBuf, total_bytes: usize) -> Result<(), String> {
    if let Ok(meta) = fs::metadata(path) {
        if meta.len() == total_bytes as u64 {
            return Ok(());
        }
    }
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("create_dir_all failed: {e}"))?;
    }
    let mut file = File::create(path).map_err(|e| format!("create fixture failed: {e}"))?;
    let mut chunk = vec![0u8; 1024 * 1024];
    for (i, b) in chunk.iter_mut().enumerate() {
        *b = ((i * 31 + 17) & 0xff) as u8;
    }
    let mut remaining = total_bytes;
    while remaining > 0 {
        let n = remaining.min(chunk.len());
        file.write_all(&chunk[..n])
            .map_err(|e| format!("write fixture failed: {e}"))?;
        remaining -= n;
    }
    file.sync_all()
        .map_err(|e| format!("sync fixture failed: {e}"))?;
    Ok(())
}

/// Parses an HTTP `Range: bytes=start-end` header against a file of `total_len` bytes.
pub fn parse_byte_range(header_val: &str, total_len: u64) -> Option<(u64, u64)> {
    let spec = header_val.strip_prefix("bytes=")?;
    if spec.contains(',') {
        return None;
    }
    let (start_s, end_s) = spec.split_once('-')?;
    if total_len == 0 {
        return None;
    }
    let start: u64 = start_s.trim().parse().ok()?;
    if start >= total_len {
        return None;
    }
    let end = if end_s.trim().is_empty() {
        total_len - 1
    } else {
        end_s.trim().parse::<u64>().ok()?.min(total_len - 1)
    };
    if end < start {
        return None;
    }
    Some((start, end))
}

fn read_range_from_file(path: &PathBuf, start: u64, length: usize) -> Result<Vec<u8>, String> {
    let mut file = File::open(path).map_err(|e| format!("open fixture failed: {e}"))?;
    let file_len = file
        .metadata()
        .map_err(|e| format!("stat fixture failed: {e}"))?
        .len();
    if start >= file_len {
        return Err(format!("range start {start} past EOF {file_len}"));
    }
    let max_len = (file_len - start).min(length as u64) as usize;
    file.seek(SeekFrom::Start(start))
        .map_err(|e| format!("seek failed: {e}"))?;
    let mut buf = vec![0u8; max_len];
    file.read_exact(&mut buf)
        .map_err(|e| format!("read failed: {e}"))?;
    Ok(buf)
}

/// Handles `rbprobe://localhost/previews.bin` (with `Range` support and CORP/CORS headers for COEP pages).
pub fn handle_probe_protocol(request: Request<Vec<u8>>) -> Response<Vec<u8>> {
    let builder = || {
        Response::builder()
            .header("Cross-Origin-Resource-Policy", "same-site")
            .header("Access-Control-Allow-Origin", "*")
            .header("Access-Control-Allow-Methods", "GET, OPTIONS")
            .header("Access-Control-Allow-Headers", "Range")
            .header(
                "Access-Control-Expose-Headers",
                "Content-Range, Content-Length, Accept-Ranges",
            )
    };

    if request.method() == Method::OPTIONS {
        return builder()
            .status(StatusCode::NO_CONTENT)
            .body(Vec::new())
            .unwrap();
    }

    if request.uri().path() != "/previews.bin" {
        return builder()
            .status(StatusCode::NOT_FOUND)
            .body(b"not found".to_vec())
            .unwrap();
    }

    let path = previews_path();
    let total_len = match fs::metadata(&path) {
        Ok(m) => m.len(),
        Err(_) => {
            return builder()
                .status(StatusCode::NOT_FOUND)
                .body(b"fixture not prepared".to_vec())
                .unwrap();
        }
    };

    if let Some(range_hdr) = request
        .headers()
        .get(header::RANGE)
        .and_then(|v| v.to_str().ok())
    {
        let Some((start, end)) = parse_byte_range(range_hdr, total_len) else {
            return builder()
                .status(StatusCode::RANGE_NOT_SATISFIABLE)
                .header(header::CONTENT_RANGE, format!("bytes */{total_len}"))
                .body(Vec::new())
                .unwrap();
        };
        let len = (end - start + 1) as usize;
        return match read_range_from_file(&path, start, len) {
            Ok(bytes) => builder()
                .status(StatusCode::PARTIAL_CONTENT)
                .header(header::CONTENT_TYPE, "application/octet-stream")
                .header(header::ACCEPT_RANGES, "bytes")
                .header(
                    header::CONTENT_RANGE,
                    format!("bytes {start}-{end}/{total_len}"),
                )
                .header(header::CONTENT_LENGTH, bytes.len().to_string())
                .body(bytes)
                .unwrap(),
            Err(e) => builder()
                .status(StatusCode::INTERNAL_SERVER_ERROR)
                .body(e.into_bytes())
                .unwrap(),
        };
    }

    match read_range_from_file(&path, 0, total_len as usize) {
        Ok(bytes) => builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, "application/octet-stream")
            .header(header::ACCEPT_RANGES, "bytes")
            .header(header::CONTENT_LENGTH, bytes.len().to_string())
            .body(bytes)
            .unwrap(),
        Err(e) => builder()
            .status(StatusCode::INTERNAL_SERVER_ERROR)
            .body(e.into_bytes())
            .unwrap(),
    }
}

#[tauri::command]
pub fn probe_host_info() -> HostInfo {
    let exe_size_bytes = std::env::current_exe()
        .ok()
        .and_then(|p| fs::metadata(p).ok())
        .map(|m| m.len())
        .unwrap_or(0);
    HostInfo {
        os: std::env::consts::OS.to_string(),
        arch: std::env::consts::ARCH.to_string(),
        exe_size_bytes,
    }
}

#[tauri::command]
pub async fn probe_prepare_fixtures() -> Result<FixtureInfo, String> {
    tauri::async_runtime::spawn_blocking(|| {
        ensure_file_of_size(&previews_path(), PREVIEW_COUNT * PREVIEW_SIZE)?;
        ensure_file_of_size(&ssd_path(), SSD_BENCH_BYTES)?;
        Ok(FixtureInfo {
            preview_count: PREVIEW_COUNT,
            preview_size: PREVIEW_SIZE,
            ssd_bytes: SSD_BENCH_BYTES,
        })
    })
    .await
    .map_err(|e| format!("task join failed: {e}"))?
}

#[tauri::command]
pub async fn probe_read_range(start: u64, length: usize) -> Result<tauri::ipc::Response, String> {
    if length == 0 || length > 4 * 1024 * 1024 {
        return Err(format!("invalid probe range length: {length}"));
    }
    let bytes = tauri::async_runtime::spawn_blocking(move || {
        read_range_from_file(&previews_path(), start, length)
    })
    .await
    .map_err(|e| format!("task join failed: {e}"))??;
    Ok(tauri::ipc::Response::new(bytes))
}

#[tauri::command]
pub async fn probe_read_throughput() -> Result<ThroughputResult, String> {
    tauri::async_runtime::spawn_blocking(|| {
        let path = ssd_path();
        ensure_file_of_size(&path, SSD_BENCH_BYTES)?;
        let mut file = File::open(&path).map_err(|e| format!("open ssd fixture failed: {e}"))?;
        let mut buf = vec![0u8; 1024 * 1024];
        let mut total = 0usize;
        let mut checksum = 0u64;
        let t0 = Instant::now();
        loop {
            let n = file
                .read(&mut buf)
                .map_err(|e| format!("read failed: {e}"))?;
            if n == 0 {
                break;
            }
            total += n;
            checksum = checksum
                .wrapping_add(u64::from(buf[0]))
                .wrapping_add(u64::from(buf[n - 1]));
        }
        let elapsed_ms = t0.elapsed().as_secs_f64() * 1000.0;
        let mb_per_sec = if elapsed_ms > 0.0 {
            (total as f64 / (1024.0 * 1024.0)) / (elapsed_ms / 1000.0)
        } else {
            0.0
        };
        Ok(ThroughputResult {
            bytes: total,
            elapsed_ms,
            mb_per_sec,
            checksum,
        })
    })
    .await
    .map_err(|e| format!("task join failed: {e}"))?
}

#[tauri::command]
pub async fn probe_cleanup_fixtures() -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(|| {
        let dir = fixture_dir();
        if dir.exists() {
            fs::remove_dir_all(&dir).map_err(|e| format!("remove_dir_all failed: {e}"))?;
        }
        Ok(())
    })
    .await
    .map_err(|e| format!("task join failed: {e}"))?
}

#[cfg(windows)]
mod win_shared_buffer {
    use super::{SharedBufferResult, MAX_SHARED_BUFFER_BYTES};
    use std::cell::RefCell;
    use std::sync::mpsc;
    use std::time::Instant;
    use webview2_com::Microsoft::Web::WebView2::Win32::{
        ICoreWebView2Environment12, ICoreWebView2SharedBuffer, ICoreWebView2_17,
        COREWEBVIEW2_SHARED_BUFFER_ACCESS_READ_ONLY,
    };
    use windows::core::{w, Interface};

    thread_local! {
        static ACTIVE_BUFFER: RefCell<Option<ICoreWebView2SharedBuffer>> = const { RefCell::new(None) };
    }

    pub fn post(webview: &tauri::Webview, size_bytes: usize) -> Result<SharedBufferResult, String> {
        if size_bytes < 16 || size_bytes > MAX_SHARED_BUFFER_BYTES {
            return Err(format!(
                "size_bytes must be between 16 and {MAX_SHARED_BUFFER_BYTES}"
            ));
        }
        let (tx, rx) = mpsc::channel::<Result<SharedBufferResult, String>>();
        webview
            .with_webview(move |platform| {
                let res = (|| -> Result<SharedBufferResult, String> {
                    unsafe {
                        // Release any previous buffer before allocating a new one.
                        ACTIVE_BUFFER.with(|slot| {
                            if let Some(prev) = slot.borrow_mut().take() {
                                let _ = prev.Close();
                            }
                        });

                        let env12: ICoreWebView2Environment12 = platform
                            .environment()
                            .cast()
                            .map_err(|e| format!("ICoreWebView2Environment12 unavailable: {e}"))?;
                        let wv17: ICoreWebView2_17 = platform
                            .controller()
                            .CoreWebView2()
                            .map_err(|e| format!("CoreWebView2 failed: {e}"))?
                            .cast()
                            .map_err(|e| format!("ICoreWebView2_17 unavailable: {e}"))?;

                        let t_create = Instant::now();
                        let shared = env12
                            .CreateSharedBuffer(size_bytes as u64)
                            .map_err(|e| format!("CreateSharedBuffer({size_bytes}) failed: {e}"))?;
                        let create_ms = t_create.elapsed().as_secs_f64() * 1000.0;

                        let mut ptr: *mut u8 = std::ptr::null_mut();
                        shared
                            .Buffer(&mut ptr)
                            .map_err(|e| format!("SharedBuffer::Buffer failed: {e}"))?;
                        if ptr.is_null() {
                            let _ = shared.Close();
                            return Err("SharedBuffer::Buffer returned null".into());
                        }

                        // Write a known header + 256x256 RGBA16F sample tile + tail sentinel.
                        let t_write = Instant::now();
                        let slice = std::slice::from_raw_parts_mut(ptr, size_bytes);
                        slice[0..4].copy_from_slice(&[0x52, 0x42, 0x57, 0x30]); // "RBW0"
                        let tile_bytes = (256 * 256 * 8).min(size_bytes.saturating_sub(16));
                        // Half-float 1.0 = 0x3C00 (little-endian: [0x00, 0x3C]).
                        for px in slice[8..8 + tile_bytes].chunks_exact_mut(2) {
                            px[0] = 0x00;
                            px[1] = 0x3C;
                        }
                        slice[size_bytes - 4..size_bytes]
                            .copy_from_slice(&[0x30, 0x57, 0x42, 0x52]); // "0WBR"
                        let write_sample_ms = t_write.elapsed().as_secs_f64() * 1000.0;

                        let t_post = Instant::now();
                        wv17.PostSharedBufferToScript(
                            &shared,
                            COREWEBVIEW2_SHARED_BUFFER_ACCESS_READ_ONLY,
                            w!(r#"{"kind":"probe-shared-buffer"}"#),
                        )
                        .map_err(|e| format!("PostSharedBufferToScript failed: {e}"))?;
                        let post_ms = t_post.elapsed().as_secs_f64() * 1000.0;

                        ACTIVE_BUFFER.with(|slot| {
                            *slot.borrow_mut() = Some(shared);
                        });

                        Ok(SharedBufferResult {
                            supported: true,
                            size_bytes,
                            create_ms,
                            write_sample_ms,
                            post_ms,
                            note: "WebView2 shared buffer posted".into(),
                        })
                    }
                })();
                let _ = tx.send(res);
            })
            .map_err(|e| format!("with_webview failed: {e}"))?;
        rx.recv()
            .map_err(|e| format!("shared buffer channel closed: {e}"))?
    }

    pub fn release(webview: &tauri::Webview) -> Result<bool, String> {
        let (tx, rx) = mpsc::channel::<bool>();
        webview
            .with_webview(move |_platform| {
                let released = ACTIVE_BUFFER.with(|slot| {
                    if let Some(buf) = slot.borrow_mut().take() {
                        unsafe {
                            let _ = buf.Close();
                        }
                        true
                    } else {
                        false
                    }
                });
                let _ = tx.send(released);
            })
            .map_err(|e| format!("with_webview failed: {e}"))?;
        rx.recv()
            .map_err(|e| format!("release channel closed: {e}"))
    }
}

#[tauri::command]
pub fn probe_shared_buffer(
    webview: tauri::Webview,
    size_bytes: usize,
) -> Result<SharedBufferResult, String> {
    #[cfg(windows)]
    {
        win_shared_buffer::post(&webview, size_bytes)
    }
    #[cfg(not(windows))]
    {
        let _ = (&webview, MAX_SHARED_BUFFER_BYTES);
        Ok(SharedBufferResult {
            supported: false,
            size_bytes,
            create_ms: 0.0,
            write_sample_ms: 0.0,
            post_ms: 0.0,
            note: "WebView2 shared buffers are Windows-only".into(),
        })
    }
}

#[tauri::command]
pub fn probe_release_shared_buffer(webview: tauri::Webview) -> Result<bool, String> {
    #[cfg(windows)]
    {
        win_shared_buffer::release(&webview)
    }
    #[cfg(not(windows))]
    {
        let _ = webview;
        Ok(false)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_valid_and_invalid_byte_ranges() {
        assert_eq!(parse_byte_range("bytes=0-65535", 100_000), Some((0, 65535)));
        assert_eq!(parse_byte_range("bytes=100-", 200), Some((100, 199)));
        assert_eq!(parse_byte_range("bytes=10-500", 200), Some((10, 199)));
        assert_eq!(parse_byte_range("bytes=200-250", 200), None);
        assert_eq!(parse_byte_range("bytes=50-10", 200), None);
        assert_eq!(parse_byte_range("bytes=0-10,20-30", 200), None);
        assert_eq!(parse_byte_range("items=0-10", 200), None);
        assert_eq!(parse_byte_range("bytes=0-0", 0), None);
    }

    #[test]
    fn reads_fixture_range_correctly() {
        let dir = std::env::temp_dir().join(format!("rawboy-probe-test-{}", std::process::id()));
        let path = dir.join("sample.bin");
        ensure_file_of_size(&path, 16_384).expect("fixture created");
        let chunk = read_range_from_file(&path, 1024, 4096).expect("range read");
        assert_eq!(chunk.len(), 4096);
        assert_eq!(chunk[0], ((1024 * 31 + 17) & 0xff) as u8);
        let _ = fs::remove_dir_all(&dir);
    }
}
