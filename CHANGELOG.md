# Changelog

All notable changes to Aether are documented in this file.

## [Unreleased]

### Added
- Search benchmark with a 32-query corpus, per-category metrics, committed baselines and a CI regression check; measured real-model results are in the README.
- Index records `extraction_status`, `extraction_note` and `page_count`; folder stats report partially-OCR'd PDFs and indexes needing a rebuild, shown in the folder list.
- Moved files keep their embeddings (no re-embedding); directory moves/deletes remove stale rows.
- Media benchmark (images, OCR, speech audio, video) with a committed baseline.
- PDF results record their page (`page`), show "p. N" in the result row, and the preview jumps to that page (Multimodal engine).
- Apple Native engine now records and returns PDF page numbers (schema migration; older PDFs are re-extracted once).
- Swift CI workflow running the XCTest suite; backend-client protocol tests against a fake bridge process.
- More Swift and backend tests (overlapping roots, move identity, extraction status, stats decoding).

### Fixed
- Multimodal now indexes `.rtf` and the other text formats Native supports (`.rst`, `.tex`, `.ini`, …); previously they were silently skipped.
- Native search finds Japanese/Chinese/Korean text mid-run (substring pass).
- Native search ranking now weighs full-text match strength instead of letting the weak semantic score decide ordering.
- PDF chunks no longer span pages, so page numbers are exact for short pages.
- Backend responses split in the middle of a multi-byte UTF-8 character were silently dropped by the Swift client, hanging the request until timeout.

### Changed
- Overlapping indexed roots: the deepest root owns a file, and removing a parent keeps files owned by a nested root.
- README/landing wording: "100% local/offline" replaced with accurate privacy claims; Multimodal marked experimental and media examples marked unbenchmarked.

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
