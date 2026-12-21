//! The generated bindings (`build.rs`).

macro_rules! bindings {
    ($name:ident, $file:literal) => {
        #[allow(
            non_camel_case_types,
            non_snake_case,
            non_upper_case_globals,
            dead_code,
            clippy::all
        )]
        pub mod $name {
            include!(concat!(env!("OUT_DIR"), "/", $file));
        }
    };
}

bindings!(native, "native.rs");
bindings!(pack, "pack.rs");
bindings!(jpeg, "jpeg.rs");
