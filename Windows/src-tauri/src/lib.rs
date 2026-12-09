mod bridge;

use bridge::PythonBridge;
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use tauri::{
    menu::{Menu, MenuItem},
    tray::TrayIconBuilder,
    AppHandle, Emitter, Manager, State, WindowEvent,
};

static SUPPRESS_BLUR_HIDE: AtomicBool = AtomicBool::new(false);
use tauri_plugin_autostart::MacosLauncher;
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_global_shortcut::{Code, GlobalShortcutExt, Modifiers, Shortcut, ShortcutState};
use tauri_plugin_opener::OpenerExt;

#[derive(Serialize)]
struct WindowsAppEntry {
    name: String,
    path: String,
}

#[tauri::command]
async fn rpc_call(
    app: AppHandle,
    bridge: State<'_, PythonBridge>,
    cmd: String,
    args: Option<Value>,
) -> Result<Value, String> {
    bridge
        .request(&app, &cmd, args.unwrap_or_else(|| json!({})))
        .await
}

#[tauri::command]
async fn restart_backend(app: AppHandle, bridge: State<'_, PythonBridge>) -> Result<(), String> {
    bridge.restart(&app).await
}

#[tauri::command]
async fn pick_folder(app: AppHandle) -> Result<Option<String>, String> {
    SUPPRESS_BLUR_HIDE.store(true, Ordering::SeqCst);
    let picked = app.dialog().file().blocking_pick_folder();
    SUPPRESS_BLUR_HIDE.store(false, Ordering::SeqCst);
    Ok(picked.map(|p| p.to_string()))
}

#[tauri::command]
async fn open_file(app: AppHandle, path: String) -> Result<(), String> {
    app.opener()
        .open_path(path, None::<&str>)
        .map_err(|e| format!("Failed to open file: {e}"))
}

#[tauri::command]
async fn reveal_in_explorer(path: String) -> Result<(), String> {
    #[cfg(target_os = "windows")]
    {
        Command::new("explorer")
            .arg(format!("/select,{path}"))
            .spawn()
            .map_err(|e| format!("Failed to launch Explorer: {e}"))?;
        return Ok(());
    }
    #[cfg(target_os = "macos")]
    {
        Command::new("open")
            .args(["-R", &path])
            .spawn()
            .map_err(|e| format!("Failed to reveal in Finder: {e}"))?;
        return Ok(());
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos")))]
    {
        let _ = path;
        Ok(())
    }
}

#[tauri::command]
fn list_windows_apps() -> Vec<WindowsAppEntry> {
    let mut roots: Vec<PathBuf> = Vec::new();
    if let Ok(appdata) = std::env::var("APPDATA") {
        roots.push(Path::new(&appdata).join("Microsoft\\Windows\\Start Menu\\Programs"));
    }
    if let Ok(progdata) = std::env::var("ProgramData") {
        roots.push(Path::new(&progdata).join("Microsoft\\Windows\\Start Menu\\Programs"));
    }

    let mut apps = Vec::new();
    let mut seen = HashSet::new();
    for root in roots {
        collect_lnk_apps(&root, &mut seen, &mut apps);
    }
    apps.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
    apps
}

fn collect_lnk_apps(dir: &Path, seen: &mut HashSet<String>, out: &mut Vec<WindowsAppEntry>) {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            collect_lnk_apps(&path, seen, out);
            continue;
        }
        let is_lnk = path
            .extension()
            .and_then(|e| e.to_str())
            .map(|e| e.eq_ignore_ascii_case("lnk"))
            .unwrap_or(false);
        if !is_lnk {
            continue;
        }
        if let Some(stem) = path.file_stem().and_then(|s| s.to_str()) {
            let lower = stem.to_lowercase();
            if lower.contains("uninstall") || seen.contains(&lower) {
                continue;
            }
            seen.insert(lower);
            out.push(WindowsAppEntry {
                name: stem.to_string(),
                path: path.to_string_lossy().to_string(),
            });
        }
    }
}

#[tauri::command]
async fn setup_python_backend(app: AppHandle) -> Result<String, String> {
    let script = bridge::locate_setup_script(&app)
        .ok_or_else(|| "Could not locate setup-backend.ps1".to_string())?;
    #[cfg(target_os = "windows")]
    {
        let output = tokio::process::Command::new("powershell")
            .args([
                "-NoProfile",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
                &script.to_string_lossy(),
            ])
            .output()
            .await
            .map_err(|e| format!("Failed to run setup-backend.ps1: {e}"))?;
        if !output.status.success() {
            let err = String::from_utf8_lossy(&output.stderr);
            return Err(format!("Backend setup failed: {}", err.trim()));
        }
        return Ok("Python backend setup complete.".to_string());
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = script;
        Err("setup-backend.ps1 can only run on Windows.".to_string())
    }
}

#[tauri::command]
fn hide_window(app: AppHandle) {
    if let Some(win) = app.get_webview_window("main") {
        let _ = win.hide();
    }
}

fn show_and_focus_launcher(app: &AppHandle) {
    if let Some(win) = app.get_webview_window("main") {
        let _ = win.show();
        let _ = win.set_focus();
        let _ = app.emit("focus-search", ());
    }
}

fn toggle_launcher(app: &AppHandle) {
    if let Some(win) = app.get_webview_window("main") {
        if win.is_visible().unwrap_or(false) {
            let _ = win.hide();
        } else {
            show_and_focus_launcher(app);
        }
    }
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .manage(PythonBridge::new())
        .plugin(tauri_plugin_autostart::init(
            MacosLauncher::LaunchAgent,
            None,
        ))
        .plugin(tauri_plugin_clipboard_manager::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(
            tauri_plugin_global_shortcut::Builder::new()
                .with_handler(|app, _shortcut, event| {
                    if event.state == ShortcutState::Pressed {
                        toggle_launcher(app);
                    }
                })
                .build(),
        )
        .setup(|app| {
            let shortcut = Shortcut::new(Some(Modifiers::ALT), Code::Space);
            let _ = app.global_shortcut().register(shortcut);

            let open_item = MenuItem::with_id(app, "open", "Open Aether", true, None::<&str>)?;
            let quit_item = MenuItem::with_id(app, "quit", "Quit", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&open_item, &quit_item])?;

            TrayIconBuilder::new()
                .menu(&menu)
                .tooltip("Aether (Alt+Space)")
                .on_menu_event(|app, event| match event.id.as_ref() {
                    "open" => show_and_focus_launcher(app),
                    "quit" => app.exit(0),
                    _ => {}
                })
                .build(app)?;

            Ok(())
        })
        .on_window_event(|window, event| match event {
            WindowEvent::CloseRequested { api, .. } => {
                api.prevent_close();
                let _ = window.hide();
            }
            WindowEvent::Focused(false) => {
                if !SUPPRESS_BLUR_HIDE.load(Ordering::SeqCst) {
                    let _ = window.hide();
                }
            }
            _ => {}
        })
        .invoke_handler(tauri::generate_handler![
            rpc_call,
            restart_backend,
            setup_python_backend,
            pick_folder,
            open_file,
            reveal_in_explorer,
            list_windows_apps,
            hide_window
        ])
        .run(tauri::generate_context!())
        .expect("error while running Aether Windows");
}
