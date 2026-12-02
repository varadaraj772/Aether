# Changelog

All notable changes to Aether are documented in this file.

## [0.2.0] - 2026-12-02

### Added
- **Apple Native Search Engine (Default):** 100% SwiftUI & built-in macOS frameworks (`SQLite3 FTS5`, `NLEmbedding`, `Accelerate` `vDSP`, `PDFKit`, Apple `Vision` OCR, `CryptoKit` SHA-256). Ships as a self-contained ~2.1–3.3 MB unsigned `.dmg` with zero Python required.
- **Optional Multimodal Engine (`EmbeddingGemma 2`):** Toggleable in **Settings → Search Engine** with one-click setup (`~/.aether/venv`) for text, code, `.pages`, images, audio, and video semantic search.
- **Spotlight-Style Launcher Upgrades:**
  - `LSUIElement` menu-bar agent mode (no Dock icon, runs in the background like Alfred/Raycast).
  - App launching (`/Applications`, `/System/Applications`, `~/Applications`) with native app icons.
  - Safe recursive-descent math calculator & unit converter (`km/mi`, `kg/lb`, `c/f`, `gb/mb`).
  - Local SQLite clipboard history (`~/.aether/clipboard.sqlite`, type `cb` or `cb <query>`).
  - System commands (`Open Workspace`, `Find Duplicate Files`, `Toggle Appearance`, `Open Settings`, `Sleep Display`).
- **Search Operators:** `kind:<ext|docs|code|data|images>`, `in:<folder>`, `after:YYYY-MM-DD`, and `"exact phrase"`.
- **macOS Settings & Polish:** Launch at Login (`SMAppService.mainApp`), customizable global hotkey presets (`⌘⇧Space`, `⌥Space`, `⌃Space`, `⌘⌥Space`), and native `NavigationSplitView` + `.toolbar` + `.searchable` workspace with Finder context menu (`Open`, `Reveal in Finder`, `Copy Path`, `Move to Trash`).
- **Packaging & CI:** Added `Scripts/package-dmg.sh` and `.github/workflows/release-dmg.yml` for automated unsigned DMG releases.
- **Icon & Landing Page:** New geometric SVG app icon/favicons and macOS-styled landing page with `llms.txt` and SEO/AEO/LLMO structured data.

### Fixed
- Restored `SearchResultItem.relevancePercent` for Release builds.
- Standardized symlinked folder/file paths in `NativeBackend` so `folder_stats` and scoped search match consistently.
- Resolved `NLEmbedding` concurrent access race, PDF OCR per-page memory accumulation (`autoreleasepool`), overlapping index-job state race, and SQL `LIKE` wildcard edge cases.
- Serialized `SentenceTransformer.encode()` across indexing and search threads, added PyTorch MPS cache cleanup, and bounded `watcher.py` debounce state.

## [0.1.0] - 2026-10-11

- Initial open-source release with SwiftUI launcher/workspace and Python + LanceDB + `EmbeddingGemma 2` backend.
