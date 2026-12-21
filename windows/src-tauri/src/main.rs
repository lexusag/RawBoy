// Prevents an extra console window on Windows in release builds; debug builds keep stderr visible for startup logs.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    rawboy_desktop_lib::run();
}
