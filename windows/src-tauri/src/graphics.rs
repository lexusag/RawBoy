//! Tells the page when WebView2's graphics process ended, and why. WebView2 starts another one; the page draws again.

use tauri::plugin::{Builder, TauriPlugin};
use tauri::webview::PlatformWebview;
use tauri::Runtime;
use webview2_com::Microsoft::Web::WebView2::Win32::{
    ICoreWebView2ProcessFailedEventArgs2, COREWEBVIEW2_PROCESS_FAILED_KIND,
    COREWEBVIEW2_PROCESS_FAILED_KIND_GPU_PROCESS_EXITED, COREWEBVIEW2_PROCESS_FAILED_REASON,
};
use webview2_com::ProcessFailedEventHandler;
use windows::core::Interface;

pub fn init<R: Runtime>() -> TauriPlugin<R> {
    Builder::new("graphics")
        .on_webview_ready(|webview| {
            let page = webview.clone();
            let _ = webview.with_webview(move |platform| {
                let told = watch(&platform, move |reason, exit_code| {
                    eprintln!("[graphics] stopped, reason {reason}, exit code {exit_code}");
                    let _ = page.eval(format!(
                        "dispatchEvent(new CustomEvent('rawboy-graphics-stopped', {{ detail: {{ reason: {reason}, exitCode: {exit_code} }} }}))"
                    ));
                });
                if let Err(e) = told {
                    eprintln!("[graphics] not watched: {e}");
                }
            });
        })
        .build()
}

/// Calls [stopped] on the UI thread with WebView2's reason and the process's exit code.
fn watch(
    platform: &PlatformWebview,
    stopped: impl Fn(i32, i32) + 'static,
) -> windows::core::Result<()> {
    let handler = ProcessFailedEventHandler::create(Box::new(move |_, args| {
        let Some(args) = args else { return Ok(()) };
        let mut kind = COREWEBVIEW2_PROCESS_FAILED_KIND::default();
        unsafe { args.ProcessFailedKind(&mut kind)? };
        if kind != COREWEBVIEW2_PROCESS_FAILED_KIND_GPU_PROCESS_EXITED {
            return Ok(());
        }
        let args: ICoreWebView2ProcessFailedEventArgs2 = args.cast()?;
        let mut reason = COREWEBVIEW2_PROCESS_FAILED_REASON::default();
        let mut exit_code = 0;
        unsafe {
            args.Reason(&mut reason)?;
            args.ExitCode(&mut exit_code)?;
        }
        stopped(reason.0, exit_code);
        Ok(())
    }));
    let mut token = 0;
    unsafe {
        platform
            .controller()
            .CoreWebView2()?
            .add_ProcessFailed(&handler, &mut token)
    }
}
