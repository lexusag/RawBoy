//! Generates the bindings from the C headers the engine is built from, so they can't drift apart.
//!
//! Three sets, each a struct of function pointers looked up when the library is loaded (nothing links to the DLLs):
//! the Packer's and JPEG XL's functions exist only in builds with the Adobe DNG SDK, so a library without them must still load.

use std::env;
use std::path::PathBuf;

fn main() {
    let out = PathBuf::from(env::var("OUT_DIR").expect("OUT_DIR"));
    let headers = PathBuf::from(env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR"))
        .join("../../../ios/native");
    let native = headers.join("rawboy_native.h");
    let jpeg = headers.join("rawboy_jpeg.h");
    println!("cargo:rerun-if-changed={}", native.display());
    println!("cargo:rerun-if-changed={}", jpeg.display());

    let sets: [(&PathBuf, &str, &str, &str); 3] = [
        (
            &native,
            "NativeApi",
            "native.rs",
            "rb_(has_dng_sdk|open|open_draft|close|display_referred|width|height|full_width|full_height|as_shot_white|iso|baseline_exposure|clip_level\
             |camera|decoder|lens_name|metadata|lens_info|lens_shading|depth_info|depth_data|depth_millimetres\
             |downsample_region|copy_tile|noise_level|detect_blemishes|free_floats|sync_heal)",
        ),
        (
            &native,
            "SdkApi",
            "sdk.rs",
            "rb_(pack_inspect|pack_to_file|jxl_decode|jxl_free)",
        ),
        (
            &jpeg,
            "JpegApi",
            "jpeg.rs",
            "rb_(jpeg_(begin|write_exif|write_rows|finish|abort|encode_preview)|downscaler_(create|max_output_rows|push|finish|destroy))",
        ),
    ];
    for (header, name, file, functions) in sets {
        bindgen::Builder::default()
            .header(header.to_string_lossy())
            .allowlist_function(functions)
            .allowlist_type(if name == "SdkApi" { "RBPackMode" } else { "" })
            .dynamic_library_name(name)
            .dynamic_link_require_all(true)
            .layout_tests(false)
            .generate()
            .expect("bindings from the engine's headers (needs libclang: set LIBCLANG_PATH)")
            .write_to_file(out.join(file))
            .expect("write bindings");
    }
}
