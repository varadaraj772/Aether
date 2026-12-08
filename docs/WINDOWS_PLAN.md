# Aether for Windows — Implementation Plan

**Stack:** Tauri v2 (Rust + HTML/CSS/TS) + existing Python Multimodal Backend (`Backend/bridge.py` + `google/embeddinggemma-2` + LanceDB)

---

## Architecture Overview

```
┌────────────────────────────────────────────────────────┐
│  Tauri Windows App (Windows/)                          │
│  ├─ Frontend (HTML/CSS/TS): Launcher, Folders, Preview │
│  └─ Rust Core: Global hotkey, Tray, File dialog,       │
│                Explorer/Shell open, Bridge process     │
└──────────────────────────┬─────────────────────────────┘
                           │ stdin / stdout (JSON-RPC)
                           ▼
┌────────────────────────────────────────────────────────┐
│  Shared Python Backend (Backend/bridge.py)             │
│  ├─ EmbeddingGemma 2 (CUDA / CPU)                      │
│  ├─ LanceDB (~/.aether/db or %USERPROFILE%\.aether\db) │
│  └─ Extractors (PDF/OCR, DOCX, XLSX, PPTX, Code, Media)│
└────────────────────────────────────────────────────────┘
```

---

## Phase 1: Make `Backend/` Windows-Compatible

1. **Guard macOS-only calls**
   - `Backend/notify.py`: Guard `osascript` with `sys.platform == "darwin"` (no-op or optional Windows toast on `win32`).
   - `Backend/indexer.py`: In `extract_pages_text()`, skip `.pages` AppleScript export when `sys.platform != "darwin"` (and omit `.pages` from `SUPPORTED_EXTENSIONS` on non-macOS).
2. **Windows path & SQL handling**
   - Verify `Backend/indexer.py` (`_normalize_folder`, `_path_in_folder`, `should_skip_path`, and LanceDB `LIKE` escaping) with Windows drive letters and backslashes (`C:\...`).
   - Note: LanceDB SQL string escaping (`_escape_sql`) and `os.path.normpath` should be covered by unit tests on Windows paths.
3. **Device / PyTorch support**
   - `Backend/models.py`: `torch.backends.mps` check is already guarded; verify CUDA (`torch.cuda.is_available()`) and CPU fallback work cleanly on Windows.
4. **Windows setup script**
   - Add `Scripts/setup-backend.ps1` (mirroring `Scripts/setup-backend.sh`) to create the Python venv (`%USERPROFILE%\.aether\venv` or `Backend\venv`) and install `Backend/requirements.txt`.

---

## Phase 2: Scaffold Tauri Windows App (`Windows/`)

1. **Project setup**
   - Initialize Tauri v2 app in `Windows/` (`src-tauri/` for Rust, `src/` for HTML/CSS/TS).
   - Configure frameless, transparent/rounded floating launcher window (`decorations: false`, `alwaysOnTop: true`, centered on active monitor, hidden from taskbar when dismissed).
2. **Rust <-> Python Bridge (`src-tauri/src/bridge.rs`)**
   - Spawn `python Backend/bridge.py` (locating venv in `%USERPROFILE%\.aether\venv\Scripts\python.exe` or `Backend\venv\Scripts\python.exe`).
   - Set env vars (`PYTHONUNBUFFERED=1`, `HF_HUB_DISABLE_PROGRESS_BARS=1`, `HF_HUB_DISABLE_TELEMETRY=1`, `TOKENIZERS_PARALLELISM=false`).
   - Implement async stdin/stdout JSON-RPC request/response matcher (matching `id`), plus stderr event parsing for `MODEL_PROGRESS:` and `INDEX_PROGRESS:` -> emit Tauri events to the frontend.
   - Auto-restart / Retry support if the Python process exits unexpectedly.
3. **Desktop integration (Rust)**
   - **Global Hotkey:** `tauri-plugin-global-shortcut` (e.g., `Alt+Space` or `Ctrl+Shift+Space`) to toggle the launcher window.
   - **System Tray:** `TrayIconBuilder` with Open, Re-index All, and Quit actions.
   - **OS Actions:** Native folder picker (`tauri-plugin-dialog`), "Open File" (`ShellExecute` / `opener`), and "Show in Explorer" (`explorer /select,<path>`).
   - **Live File Watcher:** Use `watchdog` (already in `Backend/watcher.py`, which uses `ReadDirectoryChangesW` on Windows) or `notify` crate in Rust.

---

## Phase 3: Frontend UI (HTML/CSS/TS)

Implement the core views talking to Rust commands (mirroring the macOS app's flows):
1. **Onboarding / Model Setup View**
   - Detect/run `Backend` setup, call `warmup`, and show `MODEL_PROGRESS:` status (`downloading` / `loading` / `ready` / `error`).
   - Folder selection + Excluded folder names (`load_config`, `save_excluded_dirs`).
2. **Launcher / Search View**
   - Debounced search calling `search` RPC.
   - Support existing query filters (`kind:`, `in:`, `after:`, `"exact phrase"`).
   - Keyboard navigation (`Up`/`Down`, `Enter` to open, `Ctrl+Enter` to reveal in Explorer, `Esc` to hide).
   - Recent & saved searches (`recent_searches`, `saved_searches`).
3. **Results & Preview Panel**
   - File icon/badge, path, snippet/match score, and preview pane (`preview` RPC + image/media thumbnail rendering).
   - Related files (`related` RPC) and duplicate detection (`duplicates` RPC).
4. **Folders & Indexing Panel**
   - Add/remove folders (`save_folder`, `remove_folder`, `delete_folder`, `folder_stats`).
   - Trigger `index_folder` / `index_all`, show `index_progress`, and support `cancel_index`.

---

## Phase 4: Packaging & Verification

1. **Testing**
   - Run `Backend/tests/` on Windows (including path normalization, bridge recovery, and search tests).
   - Test `google/embeddinggemma-2` on Windows with both CPU and NVIDIA CUDA.
   - Test spaces/Unicode/non-ASCII paths (e.g., Hungarian filenames and content) and UNC/SMB network paths.
2. **Installer**
   - Build Windows installer via `tauri build` (NSIS `.exe` / `.msi`), bundling `Backend/*.py` and `Scripts/setup-backend.ps1` as resources.
