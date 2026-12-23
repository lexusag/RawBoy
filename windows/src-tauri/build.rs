use tauri_build::{Attributes, DefaultPermissionRule, InlinedPlugin};

fn main() {
    // `src/photos.rs` and what it takes in; the window's capability names it like any other plugin.
    let photos = InlinedPlugin::new()
        .commands(&[
            "engine",
            "open",
            "close",
            "downsample",
            "copy_tile",
            "noise_level",
            "detect_blemishes",
            "sync_heal",
            "decode_jxl",
            "begin_jpeg",
            "begin_tiff",
            "write_rows",
            "finish_image",
            "keep_file",
            "drop_file",
            "downscaler",
            "downscaler_push",
            "downscaler_finish",
            "downscaler_drop",
            "row_memory",
            "drop_row_memory",
            "inspect_raw",
            "pack_raw",
            "stop_packing",
            "ai",
            "ai_denoise",
            "ai_cancel",
            "ai_depth",
        ])
        .default_permission(DefaultPermissionRule::AllowAllCommands);
    tauri_build::try_build(Attributes::new().plugin("photos", photos)).expect("tauri-build");
}
