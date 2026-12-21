use std::ffi::{c_char, CStr};
use std::fmt;

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Error {
    /// The engine's DLLs can't be used: missing, for another processor, or without a function this crate needs.
    Load(String),
    /// The engine refused or failed; its own message.
    Engine(String),
    /// The caller stopped the work ([`crate::CancelToken`]).
    Cancelled,
    /// The arguments don't fit together (a buffer's size, a tile outside the image).
    Invalid(String),
    Io(String),
    /// A Rust panic while working, caught.
    Panic(String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::Load(m) => write!(f, "native engine not available: {m}"),
            Error::Engine(m) | Error::Invalid(m) | Error::Io(m) => f.write_str(m),
            Error::Cancelled => f.write_str("cancelled"),
            Error::Panic(m) => write!(f, "internal error: {m}"),
        }
    }
}

impl std::error::Error for Error {}

/// The buffer the C API writes its error message into.
pub(crate) struct Message([c_char; 512]);

impl Message {
    pub fn new() -> Self {
        Message([0; 512])
    }

    pub fn ptr(&mut self) -> *mut c_char {
        self.0.as_mut_ptr()
    }

    pub fn len(&self) -> usize {
        self.0.len()
    }

    pub fn into_error(self) -> Error {
        match text(&self.0) {
            m if m == "cancelled" => Error::Cancelled,
            m if m.is_empty() => Error::Engine("unknown error".into()),
            m => Error::Engine(m),
        }
    }
}

/// A NUL-terminated C array as text (metadata isn't always UTF-8).
pub(crate) fn text(chars: &[c_char]) -> String {
    let bytes: Vec<u8> = chars
        .iter()
        .take_while(|&&c| c != 0)
        .map(|&c| c as u8)
        .collect();
    String::from_utf8_lossy(&bytes).into_owned()
}

/// # Safety
/// [s] is NULL or a NUL-terminated string.
pub(crate) unsafe fn text_at(s: *const c_char) -> String {
    if s.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(s) }.to_string_lossy().into_owned()
}
