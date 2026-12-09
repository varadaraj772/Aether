use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::Arc;
use tauri::{AppHandle, Emitter, Manager};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::process::{Child, ChildStdin, Command};
use tokio::sync::{oneshot, Mutex};
use tokio::time::{timeout, Duration};

struct BridgeInner {
    child: Option<Child>,
    stdin: Option<ChildStdin>,
    pending: Arc<Mutex<HashMap<i64, oneshot::Sender<Result<Value, String>>>>>,
}

pub struct PythonBridge {
    inner: Arc<Mutex<BridgeInner>>,
    next_id: AtomicI64,
}

impl PythonBridge {
    pub fn new() -> Self {
        Self {
            inner: Arc::new(Mutex::new(BridgeInner {
                child: None,
                stdin: None,
                pending: Arc::new(Mutex::new(HashMap::new())),
            })),
            next_id: AtomicI64::new(1),
        }
    }

    pub async fn ensure_started(&self, app: &AppHandle) -> Result<(), String> {
        let mut guard = self.inner.lock().await;
        if let Some(child) = guard.child.as_mut() {
            if let Ok(None) = child.try_wait() {
                return Ok(());
            }
        }

        let (python_bin, bridge_path) = locate_backend(app)?;
        let backend_dir = bridge_path
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| PathBuf::from("."));

        let mut cmd = Command::new(&python_bin);
        cmd.arg(&bridge_path)
            .current_dir(&backend_dir)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .env("PYTHONUNBUFFERED", "1")
            .env("HF_HUB_DISABLE_PROGRESS_BARS", "1")
            .env("HF_HUB_DISABLE_TELEMETRY", "1")
            .env("TRANSFORMERS_VERBOSITY", "error")
            .env("TOKENIZERS_PARALLELISM", "false");

        #[cfg(target_os = "windows")]
        {
            const CREATE_NO_WINDOW: u32 = 0x08000000;
            cmd.creation_flags(CREATE_NO_WINDOW);
        }

        let mut child = cmd
            .spawn()
            .map_err(|e| format!("Failed to start Python backend ({}): {e}", python_bin.display()))?;

        let stdin = child.stdin.take().ok_or("Failed to open backend stdin")?;
        let stdout = child.stdout.take().ok_or("Failed to open backend stdout")?;
        let stderr = child.stderr.take().ok_or("Failed to open backend stderr")?;

        let pending = Arc::clone(&guard.pending);
        let app_out = app.clone();
        tokio::spawn(async move {
            let mut lines = BufReader::new(stdout).lines();
            while let Ok(Some(line)) = lines.next_line().await {
                if line.trim().is_empty() {
                    continue;
                }
                let Ok(parsed) = serde_json::from_str::<Value>(&line) else {
                    continue;
                };
                let Some(id) = parsed.get("id").and_then(|v| v.as_i64()) else {
                    continue;
                };
                if let Some(tx) = pending.lock().await.remove(&id) {
                    if parsed.get("ok").and_then(|v| v.as_bool()) == Some(true) {
                        let data = parsed.get("data").cloned().unwrap_or(Value::Null);
                        let _ = tx.send(Ok(data));
                    } else {
                        let err = parsed
                            .get("error")
                            .and_then(|v| v.as_str())
                            .unwrap_or("Backend error")
                            .to_string();
                        let _ = tx.send(Err(err));
                    }
                }
            }
            // Fail any remaining waiters if stdout closes unexpectedly.
            let mut map = pending.lock().await;
            for (_, tx) in map.drain() {
                let _ = tx.send(Err("Backend process terminated".to_string()));
            }
            let _ = app_out.emit("backend-terminated", ());
        });

        let app_err = app.clone();
        tokio::spawn(async move {
            let mut lines = BufReader::new(stderr).lines();
            while let Ok(Some(line)) = lines.next_line().await {
                if let Some(stage) = line.strip_prefix("MODEL_PROGRESS:") {
                    let _ = app_err.emit("model-progress", stage.trim());
                } else if let Some(payload) = line.strip_prefix("AETHER_PROGRESS:") {
                    if let Ok(val) = serde_json::from_str::<Value>(payload.trim()) {
                        let _ = app_err.emit("index-progress", val);
                    }
                }
            }
        });

        guard.child = Some(child);
        guard.stdin = Some(stdin);
        Ok(())
    }

    pub async fn request(&self, app: &AppHandle, cmd: &str, args: Value) -> Result<Value, String> {
        self.ensure_started(app).await?;
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let payload = json!({
            "id": id,
            "cmd": cmd,
            "args": args,
        });
        let encoded = format!("{}\n", payload);

        let (tx, rx) = oneshot::channel();
        {
            let mut guard = self.inner.lock().await;
            guard.pending.lock().await.insert(id, tx);
            let stdin = guard
                .stdin
                .as_mut()
                .ok_or_else(|| "Backend stdin unavailable".to_string())?;
            if let Err(e) = stdin.write_all(encoded.as_bytes()).await {
                guard.pending.lock().await.remove(&id);
                return Err(format!("Failed writing to backend: {e}"));
            }
            if let Err(e) = stdin.flush().await {
                guard.pending.lock().await.remove(&id);
                return Err(format!("Failed flushing backend stdin: {e}"));
            }
        }

        let wait_secs = match cmd {
            "search" | "ping" | "preview" | "index_status" => 30,
            "warmup" => 300,
            "duplicates" => 600,
            _ => 120,
        };
        match timeout(Duration::from_secs(wait_secs), rx).await {
            Ok(Ok(res)) => res,
            Ok(Err(_)) => Err("Backend response channel closed".to_string()),
            Err(_) => {
                self.inner.lock().await.pending.lock().await.remove(&id);
                Err(format!("Backend request '{cmd}' timed out after {wait_secs}s"))
            }
        }
    }

    pub async fn restart(&self, app: &AppHandle) -> Result<(), String> {
        {
            let mut guard = self.inner.lock().await;
            if let Some(mut child) = guard.child.take() {
                let _ = child.kill().await;
            }
            guard.stdin = None;
            let mut pending = guard.pending.lock().await;
            for (_, tx) in pending.drain() {
                let _ = tx.send(Err("Backend restarted".to_string()));
            }
        }
        self.ensure_started(app).await
    }
}

fn locate_backend(app: &AppHandle) -> Result<(PathBuf, PathBuf), String> {
    let mut bridge_candidates = Vec::new();
    if let Ok(res_dir) = app.path().resource_dir() {
        bridge_candidates.push(res_dir.join("Backend").join("bridge.py"));
        bridge_candidates.push(res_dir.join("bridge.py"));
    }
    if let Ok(cwd) = std::env::current_dir() {
        bridge_candidates.push(cwd.join("Backend").join("bridge.py"));
        bridge_candidates.push(cwd.join("..").join("Backend").join("bridge.py"));
        bridge_candidates.push(cwd.join("..").join("..").join("Backend").join("bridge.py"));
    }

    let bridge_path = bridge_candidates
        .into_iter()
        .find(|p| p.is_file())
        .ok_or_else(|| "Could not locate Backend/bridge.py".to_string())?;

    let backend_dir = bridge_path.parent().unwrap_or_else(|| Path::new("."));
    let mut python_candidates = Vec::new();

    if let Ok(home) = std::env::var("USERPROFILE").or_else(|_| std::env::var("HOME")) {
        let home_path = PathBuf::from(home);
        python_candidates.push(home_path.join(".aether").join("venv").join("Scripts").join("python.exe"));
        python_candidates.push(home_path.join(".aether").join("venv").join("bin").join("python"));
    }
    python_candidates.push(backend_dir.join("venv").join("Scripts").join("python.exe"));
    python_candidates.push(backend_dir.join("venv").join("bin").join("python"));

    let python_bin = python_candidates
        .into_iter()
        .find(|p| p.is_file())
        .unwrap_or_else(|| {
            if cfg!(target_os = "windows") {
                PathBuf::from("python")
            } else {
                PathBuf::from("python3")
            }
        });

    Ok((python_bin, bridge_path))
}

pub fn locate_setup_script(app: &AppHandle) -> Option<PathBuf> {
    let mut candidates = Vec::new();
    if let Ok(res_dir) = app.path().resource_dir() {
        candidates.push(res_dir.join("Scripts").join("setup-backend.ps1"));
        candidates.push(res_dir.join("setup-backend.ps1"));
    }
    if let Ok(cwd) = std::env::current_dir() {
        candidates.push(cwd.join("Scripts").join("setup-backend.ps1"));
        candidates.push(cwd.join("..").join("Scripts").join("setup-backend.ps1"));
        candidates.push(cwd.join("..").join("..").join("Scripts").join("setup-backend.ps1"));
    }
    candidates.into_iter().find(|p| p.is_file())
}
