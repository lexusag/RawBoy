#[cfg(debug_assertions)]
use tauri::webview::PageLoadEvent;

#[cfg(debug_assertions)]
#[tauri::command]
fn log_startup_status(cross_origin_isolated: bool, origin: String) {
    eprintln!(
        "[rawboy-desktop] startup: origin={origin} crossOriginIsolated={cross_origin_isolated}"
    );
}

#[cfg(debug_assertions)]
const STARTUP_CHECK_SCRIPT: &str = r#"
(function () {
  var isolated = Boolean(self.crossOriginIsolated);
  var origin = String(self.location && self.location.origin || "");
  console.info("[rawboy-desktop] crossOriginIsolated =", isolated, "origin =", origin);
  if (window.__TAURI_INTERNALS__ && typeof window.__TAURI_INTERNALS__.invoke === "function") {
    window.__TAURI_INTERNALS__.invoke("log_startup_status", {
      crossOriginIsolated: isolated,
      origin: origin
    });
  }
})();
"#;

/// Launches the RawBoy Desktop Tauri application.
pub fn run() {
    let builder = tauri::Builder::default();

    #[cfg(debug_assertions)]
    let builder = builder
        .invoke_handler(tauri::generate_handler![log_startup_status])
        .on_page_load(|webview, payload| {
            if payload.event() == PageLoadEvent::Finished {
                let _ = webview.eval(STARTUP_CHECK_SCRIPT);
            }
        });

    builder
        .run(tauri::generate_context!())
        .expect("error while running RawBoy Desktop");
}

#[cfg(test)]
mod tests {
    const TAURI_CONF: &str = include_str!("../tauri.conf.json");

    #[test]
    fn config_sets_isolation_headers_and_identity() {
        assert!(TAURI_CONF.contains(r#""productName": "RawBoy Desktop""#));
        assert!(TAURI_CONF.contains(r#""identifier": "app.rawboy.desktop""#));
        assert!(TAURI_CONF.contains(r#""Cross-Origin-Opener-Policy": "same-origin""#));
        assert!(TAURI_CONF.contains(r#""Cross-Origin-Embedder-Policy": "require-corp""#));
    }

    #[test]
    fn config_sets_strict_csp_for_wasm_and_workers() {
        assert!(TAURI_CONF.contains("'wasm-unsafe-eval'"));
        assert!(TAURI_CONF.contains("worker-src 'self' blob:"));
        assert!(!TAURI_CONF.contains("'unsafe-eval'"));
        assert!(!TAURI_CONF.contains("default-src *"));
    }
}
