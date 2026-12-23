#[cfg(windows)]
mod ai;
#[cfg(windows)]
mod exports;
#[cfg(windows)]
mod graphics;
#[cfg(windows)]
mod photos;
#[cfg(feature = "probe")]
mod probe;
#[cfg(windows)]
mod rows;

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

/// Lets `windows/tools/smoke.mjs` watch the page. WebView2 has a variable for its arguments, but ignores it in an app run
/// as administrator (since 150), which is how CI runs everything.
#[cfg(debug_assertions)]
fn open_devtools_port(config: &mut tauri::Config, port: u16) {
    for window in &mut config.app.windows {
        let args = window.additional_browser_args.get_or_insert_default();
        args.push_str(&format!(" --remote-debugging-port={port}"));
    }
}

/// Launches the RawBoy Desktop Tauri application.
pub fn run() {
    let builder = tauri::Builder::default();
    // First of all plugins: a second start of the app ends in it.
    #[cfg(windows)]
    let builder = rawboy_shell::add(builder).plugin(rawboy_host::init());

    #[cfg(feature = "probe")]
    let builder = builder
        .register_uri_scheme_protocol("rbprobe", |_ctx, req| probe::handle_probe_protocol(req));

    #[cfg(windows)]
    let builder = builder.plugin(photos::init()).plugin(graphics::init());

    #[cfg(all(debug_assertions, feature = "probe"))]
    let builder = builder.invoke_handler(tauri::generate_handler![
        log_startup_status,
        probe::probe_host_info,
        probe::probe_prepare_fixtures,
        probe::probe_read_range,
        probe::probe_read_throughput,
        probe::probe_shared_buffer,
        probe::probe_release_shared_buffer,
        probe::probe_cleanup_fixtures,
    ]);

    #[cfg(all(debug_assertions, not(feature = "probe")))]
    let builder = builder.invoke_handler(tauri::generate_handler![log_startup_status]);

    #[cfg(all(not(debug_assertions), feature = "probe"))]
    let builder = builder.invoke_handler(tauri::generate_handler![
        probe::probe_host_info,
        probe::probe_prepare_fixtures,
        probe::probe_read_range,
        probe::probe_read_throughput,
        probe::probe_shared_buffer,
        probe::probe_release_shared_buffer,
        probe::probe_cleanup_fixtures,
    ]);

    #[cfg(debug_assertions)]
    let builder = builder.on_page_load(|webview, payload| {
        if payload.event() == PageLoadEvent::Finished {
            let _ = webview.eval(STARTUP_CHECK_SCRIPT);
        }
    });

    #[cfg_attr(not(debug_assertions), allow(unused_mut))]
    let mut context = tauri::generate_context!();

    // Only release builds are told where updates are and whose signature to trust (windows-installer.yml).
    #[cfg(windows)]
    let builder = if context.config().plugins.0.contains_key("updater") {
        builder.plugin(tauri_plugin_updater::Builder::new().build())
    } else {
        builder
    };

    #[cfg(debug_assertions)]
    if let Some(port) = std::env::var("RAWBOY_DEVTOOLS_PORT")
        .ok()
        .and_then(|port| port.parse().ok())
    {
        open_devtools_port(context.config_mut(), port);
    }

    builder
        .run(context)
        .expect("error while running RawBoy Desktop");
}

#[cfg(test)]
mod tests {
    use serde_json::Value;

    fn parsed_config() -> Value {
        serde_json::from_str(include_str!("../tauri.conf.json"))
            .expect("tauri.conf.json must be valid JSON")
    }

    #[test]
    fn config_sets_isolation_headers_and_identity() {
        let cfg = parsed_config();
        assert_eq!(cfg["productName"], "RawBoy Desktop");
        assert_eq!(cfg["identifier"], "app.rawboy.desktop");
        assert_eq!(cfg["build"]["frontendDist"], "../../web/dist");

        let headers = &cfg["app"]["security"]["headers"];
        assert_eq!(headers["Cross-Origin-Opener-Policy"], "same-origin");
        assert_eq!(headers["Cross-Origin-Embedder-Policy"], "require-corp");
    }

    #[test]
    fn opens_the_desktop_page_in_the_window_the_shell_knows() {
        let cfg = parsed_config();
        let window = &cfg["app"]["windows"][0];
        assert_eq!(window["label"], "main");
        assert_eq!(window["url"], "desktop.html");
    }

    #[test]
    fn webview2_gets_wrys_arguments_and_graphics_again_after_every_failure() {
        let cfg = parsed_config();
        let args = cfg["app"]["windows"][0]["additionalBrowserArgs"]
            .as_str()
            .unwrap();
        // Arguments of our own replace wry's, which turn off what doesn't belong in an app.
        assert!(args.contains("--disable-features=msWebOOUI,msPdfOOUI,msSmartScreenProtection"));
        // Else the page gets no WebGL after its graphics failed twice. That protects from websites; this page is ours.
        assert!(args.contains("--disable-domain-blocking-for-3d-apis"));
    }

    #[test]
    fn config_sets_strict_csp_for_wasm_and_workers() {
        let cfg = parsed_config();
        let csp = cfg["app"]["security"]["csp"]
            .as_str()
            .expect("app.security.csp must be a string");
        let directives: std::collections::HashMap<&str, &str> = csp
            .split(';')
            .filter_map(|part| part.trim().split_once(' '))
            .collect();

        assert_eq!(directives.get("default-src"), Some(&"'self'"));
        assert_eq!(directives.get("object-src"), Some(&"'none'"));
        assert_eq!(directives.get("frame-ancestors"), Some(&"'none'"));
        assert_eq!(directives.get("worker-src"), Some(&"'self' blob:"));

        let script_src = directives
            .get("script-src")
            .expect("script-src directive must be present");
        assert!(script_src.contains("'wasm-unsafe-eval'"));
        assert!(!script_src.contains("'unsafe-eval'"));
        assert!(!script_src.contains('*'));
    }
}
