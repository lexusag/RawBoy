use std::env::consts::DLL_SUFFIX;
use std::fs::{self, File};
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::{ffi::CString, panic, thread};

use libloading::Library;

use crate::error::{Error, Result};
use crate::sys::{jpeg::JpegApi, native::NativeApi, sdk::SdkApi};

/// The stack for decoding and packing: LibRaw and the DNG SDK recurse and keep big arrays there. The Mac app uses the
/// same (a raw crashed it on a small thread's guard page). Address space only: pages are committed as they are touched.
const BIG_STACK: usize = 64 << 20;

/// The loaded engine. Cheap to copy; the DLLs stay loaded until the process ends.
#[derive(Clone, Copy)]
pub struct Engine {
    pub(crate) api: &'static Api,
}

pub(crate) struct Api {
    pub native: NativeApi,
    pub jpeg: JpegApi,
    /// Only in builds with the Adobe DNG SDK.
    pub sdk: Option<SdkApi>,
}

impl Engine {
    /// Loads both DLLs from [dir] (the app's own folder) and looks up every function used here. Only that folder and the
    /// system's are searched, so a DLL of the same name elsewhere on the PATH is never picked up.
    pub fn load(dir: &Path) -> Result<Engine> {
        // rawboy_native needs rawboy_jpeg: loaded first, it is found by its name.
        let jpeg = open(dir, "rawboy_jpeg")?;
        let native = open(dir, "rawboy_native")?;
        let missing = |e: libloading::Error| Error::Load(e.to_string());
        // SAFETY: the types come from the headers the DLLs are built from.
        let native = unsafe { NativeApi::from_library(native) }.map_err(missing)?;
        let jpeg = unsafe { JpegApi::from_library(jpeg) }.map_err(missing)?;
        let sdk = if unsafe { (native.rb_has_dng_sdk)() } {
            let library = open(dir, "rawboy_native")?;
            Some(unsafe { SdkApi::from_library(library) }.map_err(missing)?)
        } else {
            None
        };
        Ok(Engine {
            api: Box::leak(Box::new(Api { native, jpeg, sdk })),
        })
    }

    /// Whether DNG 1.7 (JPEG XL) opens and the Packer works: the DLLs were built with the Adobe DNG SDK.
    pub fn has_dng_sdk(&self) -> bool {
        self.api.sdk.is_some()
    }

    pub(crate) fn sdk(&self) -> Result<&'static SdkApi> {
        let missing = || Error::Engine("this build has no Adobe DNG SDK".into());
        self.api.sdk.as_ref().ok_or_else(missing)
    }
}

fn open(dir: &Path, name: &str) -> Result<Library> {
    let path = std::path::absolute(dir)
        .map_err(|e| Error::Load(format!("{}: {e}", dir.display())))?
        .join(format!("{name}{DLL_SUFFIX}"));
    // SAFETY: our own libraries; they run nothing of note when loaded.
    #[cfg(windows)]
    let library = unsafe {
        use libloading::os::windows::{
            Library as WindowsLibrary, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR,
            LOAD_LIBRARY_SEARCH_SYSTEM32,
        };
        WindowsLibrary::load_with_flags(
            &path,
            LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32,
        )
        .map(Library::from)
    };
    #[cfg(not(windows))]
    let library = unsafe { Library::new(&path) };
    library.map_err(|e| Error::Load(format!("{}: {e}", path.display())))
}

/// Runs [work] on a thread with a big stack and waits for it. A panic there becomes an error.
pub(crate) fn on_big_stack<T: Send>(work: impl FnOnce() -> Result<T> + Send) -> Result<T> {
    thread::scope(|scope| {
        thread::Builder::new()
            .name("rawboy-native".into())
            .stack_size(BIG_STACK)
            .spawn_scoped(scope, work)
            .map_err(|e| Error::Engine(format!("cannot start a thread: {e}")))?
            .join()
            .unwrap_or_else(|panic| Err(Error::Panic(panic_text(&*panic))))
    })
}

fn panic_text(panic: &(dyn std::any::Any + Send)) -> String {
    panic
        .downcast_ref::<&str>()
        .map(|s| s.to_string())
        .or_else(|| panic.downcast_ref::<String>().cloned())
        .unwrap_or_else(|| "panic".into())
}

/// Calls [f], swallowing a panic: for callbacks out of C++, which a panic must not unwind through.
pub(crate) fn no_unwind(f: impl FnOnce()) {
    let _ = panic::catch_unwind(panic::AssertUnwindSafe(f));
}

/// A new file the engine writes, removed again unless [`NewFile::keep`] is called. It must not exist yet: nothing here
/// overwrites, so a failed write can be cleaned up without ever deleting someone's file. To replace a file, write
/// beside it and rename.
pub(crate) struct NewFile {
    path: PathBuf,
    kept: bool,
}

impl NewFile {
    /// Also returns the path as the C API takes it: UTF-8.
    pub fn create(path: &Path) -> Result<(NewFile, CString)> {
        let utf8 = path
            .to_str()
            .and_then(|p| CString::new(p).ok())
            .ok_or_else(|| Error::Invalid(format!("unusable file name: {}", path.display())))?;
        File::create_new(path).map_err(|e| {
            Error::Io(match e.kind() {
                ErrorKind::AlreadyExists => format!("{} already exists", path.display()),
                _ => format!("cannot create {}: {e}", path.display()),
            })
        })?;
        let file = NewFile {
            path: path.into(),
            kept: false,
        };
        Ok((file, utf8))
    }

    pub fn keep(mut self) {
        self.kept = true;
    }
}

impl Drop for NewFile {
    fn drop(&mut self) {
        if !self.kept {
            let _ = fs::remove_file(&self.path);
        }
    }
}
