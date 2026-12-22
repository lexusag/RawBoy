use tauri_build::{Attributes, DefaultPermissionRule, InlinedPlugin};

fn main() {
    // `src/photos.rs`; the window's capability names it like any other plugin.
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
        ])
        .default_permission(DefaultPermissionRule::AllowAllCommands);
    tauri_build::try_build(Attributes::new().plugin("photos", photos)).expect("tauri-build");
}
