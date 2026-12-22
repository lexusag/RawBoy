//! Memory the page writes an export's rows into (`RowMemory.ts`): as the body of a command, 24 MP took over a second to get here.
//! `rawboy-host`'s `SharedBytes` is the other direction, for the page to keep. This memory stays ours and is used again and again.

use std::cell::RefCell;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{mpsc, Arc, Mutex};

use rawboy_host::{ErrorCode, HostError, Result, SharedRef};
use tauri::webview::PlatformWebview;
use tauri::{command, State, Webview};
use webview2_com::Microsoft::Web::WebView2::Win32::{
    ICoreWebView2Environment12, ICoreWebView2SharedBuffer, ICoreWebView2_17,
    COREWEBVIEW2_SHARED_BUFFER_ACCESS_READ_WRITE,
};
use windows::core::{Interface, HSTRING};

use crate::photos::{blocking, failed};

/// More than the page asks for at once, 256 MB or one band.
const MAX_LENGTH: usize = 1 << 30;

thread_local! {
    /// WebView2's objects belong to the UI thread, so they never leave it.
    static BUFFERS: RefCell<HashMap<u32, ICoreWebView2SharedBuffer>> = RefCell::default();
}

/// The memory the page has, by number.
#[derive(Default)]
pub struct RowMemory(Mutex<HashMap<u32, Arc<Block>>>);

impl RowMemory {
    /// For a page that is gone.
    pub fn clear(&self) {
        self.0.lock().unwrap().clear();
    }

    /// The samples the page wrote. A copy: nothing but its word keeps the page from writing on.
    pub fn read(&self, rows: SharedRows) -> Result<Vec<u16>> {
        let block = self.0.lock().unwrap().get(&rows.id).cloned();
        let block = block.ok_or_else(|| invalid("no such memory"))?;
        if rows.length > block.length || !rows.length.is_multiple_of(2) {
            return Err(invalid("not that many samples"));
        }
        let mut samples = Vec::with_capacity(rows.length / 2);
        // The block keeps its mapping while it is held here, and a mapping starts at a page of memory, so it is aligned.
        unsafe {
            std::ptr::copy_nonoverlapping(
                block.address as *const u16,
                samples.as_mut_ptr(),
                rows.length / 2,
            );
            samples.set_len(rows.length / 2);
        }
        Ok(samples)
    }
}

/// Which memory, and how many bytes of it.
#[derive(Clone, Copy, serde::Deserialize)]
pub struct SharedRows {
    id: u32,
    length: usize,
}

struct Block {
    webview: Webview,
    id: u32,
    address: usize,
    length: usize,
}

impl Drop for Block {
    fn drop(&mut self) {
        let id = self.id;
        let _ = self.webview.with_webview(move |_| {
            if let Some(buffer) = BUFFERS.with_borrow_mut(|all| all.remove(&id)) {
                let _ = unsafe { buffer.Close() };
            }
        });
    }
}

fn invalid(message: &str) -> HostError {
    HostError::new(ErrorCode::Invalid, message)
}

/// Makes [length] bytes of memory both sides see. The page takes them as it does decoded photos, by what this answers.
#[command]
pub async fn row_memory(
    webview: Webview,
    memory: State<'_, RowMemory>,
    length: usize,
) -> Result<SharedRef> {
    // Beside `SharedBytes`' numbers, which count from 1: the page tells all shared memory apart by them.
    static LAST: AtomicU32 = AtomicU32::new(1 << 31);
    if length == 0 || length > MAX_LENGTH {
        return Err(invalid("not a length for memory"));
    }
    let id = LAST.fetch_add(1, Ordering::Relaxed);
    let block = blocking(move || {
        let (tell, result) = mpsc::channel();
        webview
            .with_webview(move |platform| {
                let _ = tell.send(make(&platform, id, length));
            })
            .map_err(failed)?;
        let address = result.recv().map_err(failed)?.map_err(failed)?;
        Ok(Block {
            webview,
            id,
            address,
            length,
        })
    })
    .await?;
    memory.0.lock().unwrap().insert(id, Arc::new(block));
    Ok(SharedRef { id, length })
}

/// On the UI thread. Returns the memory's address.
fn make(platform: &PlatformWebview, id: u32, length: usize) -> windows::core::Result<usize> {
    unsafe {
        let environment: ICoreWebView2Environment12 = platform.environment().cast()?;
        let view: ICoreWebView2_17 = platform.controller().CoreWebView2()?.cast()?;
        let buffer = environment.CreateSharedBuffer(length as u64)?;
        let mut address = std::ptr::null_mut();
        let label = HSTRING::from(format!(r#"{{"rawboyShared":{id}}}"#));
        let access = COREWEBVIEW2_SHARED_BUFFER_ACCESS_READ_WRITE;
        let posted = buffer
            .Buffer(&mut address)
            .and_then(|()| view.PostSharedBufferToScript(&buffer, access, &label));
        if let Err(e) = posted {
            let _ = buffer.Close();
            return Err(e);
        }
        BUFFERS.with_borrow_mut(|all| all.insert(id, buffer));
        Ok(address as usize)
    }
}

/// Frees this side of the memory; the page has let go of its own.
#[command]
pub fn drop_row_memory(memory: State<'_, RowMemory>, id: u32) {
    memory.0.lock().unwrap().remove(&id);
}
