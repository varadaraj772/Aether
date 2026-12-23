# Aether

**Private local-first semantic and multimodal file search for macOS.**

Index folders on your Mac and search by name, content, or meaning - nothing leaves your machine.

Choose between two editions in one app:
- **Aether Apple Native** (`~2-3 MB` `.dmg`): 100% SwiftUI with SQLite FTS5, `NLEmbedding`, `PDFKit`, and Apple `Vision` OCR. Instant launch, zero Python required.
- **Aether Multimodal** (`EmbeddingGemma 2`): Local `google/embeddinggemma-2` + LanceDB for text, code, documents, `.pages`, images, audio, and video in one shared 768-d vector space.

![Platform](https://img.shields.io/badge/platform-macOS-black)
![License](https://img.shields.io/badge/license-MIT-blue)
![Python](https://img.shields.io/badge/python-3.10%2B-yellow)
![Swift](https://img.shields.io/badge/SwiftUI-native-orange)

## Why Aether?

Spotlight is great when you know the filename. Cloud AI search often wants your files. Aether sits in between:

- Search by **meaning**, keywords, or name
- Index **locally** with LanceDB + a local embedding model
- Keep a Spotlight-style **launcher** and a full **workspace** with preview & Quick Look

Product overview: [`docs/AETHER_SPEC.txt`](docs/AETHER_SPEC.txt) · Site: [aether.varada.me](https://aether.varada.me) · Source: [`landing/`](landing/)

### What you can actually search (no descriptive filenames needed)

> **Illustrative examples.** Text and media retrieval are both benchmarked (see [Measured search quality](#measured-search-quality)), but only on small synthetic corpora, so these rows show expected behaviour, not a guarantee on your own photos and recordings. Multimodal is **experimental**; Apple Native is the stable default.

| Query you type | What Aether finds locally |
|---|---|
| `dog playing on the beach` | `IMG_4821.HEIC` / `vacation_09.jpg` (Multimodal visual match) |
| `coffee shop receipt $14` | `Screenshot 2026-11-12.png` or `scan_01.pdf` (On-device OCR) |
| `whiteboard system architecture diagram` | Whiteboard photos & architecture PDFs |
| `product demo walkthrough` | `demo_cut.mov` / `client-call.m4a` (Multimodal video & audio) |
| `kind:xlsx in:finance quarterly budget` | `sheet_01.xlsx` (Spreadsheet cell & sheet-name search) |

## Features

- **Two search engines:** Instant **Apple Native** (`NLEmbedding` + SQLite FTS5 + Apple `Vision` OCR) or **Multimodal** (`google/embeddinggemma-2` + LanceDB for text, code, documents, images, audio, and video)
- **Spotlight-style launcher (`⌘⇧Space` or custom hotkey):** Search files, launch macOS apps, evaluate math/unit conversions, run system commands, and search local clipboard history (`cb <query>`)
- **Search operators:** Filter with `kind:`, `in:`, `after:YYYY-MM-DD`, and `"exact phrase"`
- Three-pane native `NavigationSplitView` workspace with `.searchable` toolbar, preview, and Quick Look
- Folder browse, smart collections, folder-scoped search
- Indexing with progress, cancel, background jobs, and index health in Settings
- On-device OCR for images and scanned PDFs
- Related files, exact SHA-256 duplicate detection (plus near-duplicates in Multimodal), live sync
- User-configurable exclude paths, Launch at Login, and menu-bar agent mode (`LSUIElement`)
- Your files never leave your Mac - no account, no telemetry. (Multimodal downloads public model weights from Hugging Face once; after that it runs fully offline.)

## Quick start

### Option 1: Homebrew (macOS)

```bash
brew tap varadaraj772/aether https://github.com/varadaraj772/Aether
brew trust varadaraj772/aether
brew install --cask varadaraj772/aether/aether
```

If Gatekeeper blocks first launch (unsigned/ad-hoc signed), run `xattr -cr /Applications/Aether.app` or **Right-click `Aether.app` → Open**.

### Option 2: Apple Native (`.dmg`, zero Python)

1. Download `Aether-Apple-Native.dmg` from [GitHub Releases](https://github.com/varadaraj772/Aether/releases/latest) (or build it locally with `./Scripts/package-dmg.sh`).
2. Drag `Aether.app` to Applications.
3. On first launch (unsigned/ad-hoc signed), **Right-click `Aether.app` → Open**.

### Option 3: Multimodal (`EmbeddingGemma 2`)

You can enable **Use EmbeddingGemma 2 (Multimodal)** directly inside **Settings → Search Engine**, or set up the Python backend from source:

- **Requirements:** macOS, Xcode, Python **3.10+**, and network access for the first-time `google/embeddinggemma-2` download from Hugging Face.

```bash
git clone https://github.com/varadaraj772/Aether.git
cd Aether
./Scripts/setup-backend.sh
open Aether.xcodeproj
```

Then run the **Aether** scheme in Xcode.

### Option 4: Windows Preview (Tauri v2 — Contributors Needed)

An experimental Windows client (`Alt+Space` global launcher, tray icon, Explorer reveal, Start Menu app search, and WinRT notifications) lives in [`Windows/`](Windows/) alongside [`Scripts/setup-backend.ps1`](Scripts/setup-backend.ps1).

We're actively looking for Windows testers and contributors to verify `cargo tauri build` and test `.msi`/`.exe` installers on Windows 10/11—see [`CONTRIBUTING.md`](CONTRIBUTING.md) or open an issue on GitHub.

The setup script:

- Creates or repairs `Backend/venv`
- Installs Python dependencies (including OCR / PDF helpers)
- Preloads the embedding model into your Hugging Face cache (first time can take a few minutes and needs network)

The verified development environment currently uses Python 3.12.13, LanceDB
0.33.0, sentence-transformers 6.1.0, transformers 5.19.0, and PyTorch
2.14.1. The application requires a compatible local Python environment;
Python, dependencies, and model weights are not embedded in the app bundle.

Cached-model offline startup has been verified with `HF_HUB_OFFLINE=1` and an
isolated `AETHER_DIR`. A first run must download the model before networking
can be disabled.

Override the interpreter if needed:

```bash
export AETHER_PYTHON=/path/to/python3
```

## Supported files & search queries

### Supported formats
- **Documents & spreadsheets:** `.pdf` (with on-device OCR for scanned pages), `.xlsx`, `.docx`, `.pptx`, `.rtf`, `.eml`, plus `.pages` in Multimodal
- **Notes, data & code (30+ languages):** `.txt`, `.md`, `.csv`, `.tsv`, `.json`, `.log`, `.yaml`, `.toml`, `.xml`, `.swift`, `.py`, `.ts`, `.tsx`, `.js`, `.jsx`, `.rs`, `.go`, `.java`, `.kt`, `.c`, `.cpp`, `.html`, `.css`, `.sql`, `.sh`, etc.
- **Images:** `.png`, `.jpg`, `.jpeg`, `.webp`, `.heic`, `.gif`, `.tiff` (Apple `Vision` OCR in Apple Native; native 768-d image embeddings + OCR in Multimodal)
- **Audio & video (Multimodal):** `.mp3`, `.wav`, `.m4a`, `.flac`, `.aac`, `.ogg`, `.mp4`, `.mov`, `.mkv`, `.webm`

### Search operators & launcher queries
- `kind:<ext|group>` — e.g. `kind:xlsx`, `kind:pdf`, `kind:swift`, `kind:docs`, `kind:code`, `kind:data`, `kind:images`
- `in:<folder>` — restrict results to paths containing a subfolder (e.g. `in:finance`)
- `after:YYYY-MM-DD` — filter files modified on or after a date
- `"exact phrase"` — exact substring match in content or filename
- **Multimodal queries (`EmbeddingGemma 2`):** search raw media with natural language even when filenames have no keywords — e.g. `dog playing on the beach` (photos), `whiteboard system architecture diagram` (diagrams/screenshots), `coffee shop receipt` (scanned PDFs), `product demo walkthrough` (`.mov`/`.mp4`), `piano voice memo` (`.mp3`/`.wav`).
- **Launcher utilities (`⌘⇧Space`):** launch macOS apps by name, evaluate math/unit conversions (`2^10`, `100 c to f`, `1024 mb to gb`), run system commands (`dark mode`, `lock screen`), or search local clipboard history (`cb <query>`).

## Usage

| Shortcut | Action |
|----------|--------|
| ⌘⇧Space | Toggle launcher / hide window |
| Esc | Back to launcher (or close Quick Look first) |
| ↑↓ | Navigate results |
| Return | Open selected file |
| ⌘Return | Open in workspace with preview |
| Space | Quick Look selected result (workspace) |
| ⌥⌘F | Toggle This Folder / All Folders scope |

### First run

1. Add folders (sidebar or drag & drop).
2. Index selected or all folders.
3. Press ⌘⇧Space and search.

## Data locations

```text
~/.aether/aether_index.sqlite   Apple Native SQLite FTS5 + vector index
~/.aether/clipboard.sqlite      Local clipboard history (last 100 items)
~/.aether/folders.json          Folders, recent/saved searches, excludes, meta
~/.aether/db/                   LanceDB vector index (Multimodal)
~/.aether/venv/                 Optional in-app Multimodal Python venv
~/.cache/huggingface/           EmbeddingGemma 2 model cache (Multimodal)
```

## Project layout

```
Aether/                 SwiftUI app
Backend/                Python JSON-RPC bridge + search/index
Scripts/                setup, package, QA checklist, icons
landing/                Marketing site (hosted at https://aether.varada.me)
docs/AETHER_SPEC.txt    Product / architecture overview
```

## Development

```bash
# Swift / native unit & integration tests (XCTest)
xcodebuild test -project Aether.xcodeproj -scheme Aether -destination 'platform=macOS' -only-testing:AetherTests CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO

# Backend tests (Multimodal Python engine)
cd Backend
./venv/bin/python -m unittest discover -s tests -v

# Package unsigned Apple Native .app and .dmg
./Scripts/package-dmg.sh
```

`Scripts/package-dmg.sh` builds a self-contained, ad-hoc signed `build/Aether-Apple-Native.dmg` that runs without Python. The optional Multimodal (`EmbeddingGemma 2`) engine remains external (`~/.aether/venv` or `Backend/venv`).

Manual QA: [`Scripts/QA_SMOKE_CHECKLIST.txt`](Scripts/QA_SMOKE_CHECKLIST.txt)

Contributing guide: [`CONTRIBUTING.md`](CONTRIBUTING.md)

## Troubleshooting

**Python backend is not available**

Run `./Scripts/setup-backend.sh` and rebuild. Use **Retry** in the app after fixing setup.

**Slow first launch**

The embedding model downloads once (needs network), then loads from cache. Later launches still spend time loading Torch/the model into memory; the UI should become usable after the backend process responds.

**Scanned PDFs have no searchable text**

Ensure OCR dependencies are installed via setup, then re-index the folder.

**Backend exited unexpectedly**

Check Console for `[Aether backend]` logs. The app attempts auto-recovery; re-index if indexing was interrupted.

**Release status**

- **Apple Native (`Aether-Apple-Native.dmg`):** Self-contained, ad-hoc signed Release `.dmg` verified via `./Scripts/package-dmg.sh`.
- **Multimodal (`EmbeddingGemma 2`, experimental):** Verified via the 68-test backend suite, real bridge-process recovery, and isolated offline backend smoke test. Requires Python 3.10+ and the Hugging Face model cache.

## Measured search quality

`Backend/benchmarks/corpus.json` is a 31-document, 32-query text corpus (filename, exact phrase, code identifier, `in:` path, and paraphrase queries). Results with the real `google/embeddinggemma-2` model, indexed through the actual indexer and searched through `search.search()` (committed in `baseline-model.json`):

| Mode | Query class | MRR | nDCG@10 | Recall@10 |
|---|---|---|---|---|
| Lexical only | filename / phrase / identifier / path | 1.00 | 1.00 | 1.00 |
| Lexical only | paraphrase ("semantic") | 0.36 | 0.43 | 0.63 |
| Hybrid + EmbeddingGemma 2 | filename / phrase / identifier / path | 1.00 | 1.00 | 1.00 |
| Hybrid + EmbeddingGemma 2 | paraphrase ("semantic") | 0.81 | 0.86 | 1.00 |

**Media (cross-modal) benchmark.** `Backend/benchmarks/media_benchmark.py` generates 22 files with meaningless names (flat-colour shapes incl. confusable pairs like red square vs red circle, rendered-text images for OCR, `say` text-to-speech clips, ffmpeg colour/fractal video), indexes them with the real model into one shared index, and runs 22 text queries (committed in `baseline-media.json`):

| Modality | Queries | Recall@1 | MRR |
|---|---|---|---|
| Image | 10 | 1.00 | 1.00 |
| OCR (text in images) | 2 | 1.00 | 1.00 |
| Audio (TTS speech) | 6 | 1.00 | 1.00 |
| Video | 4 | 1.00 | 1.00 |

This only shows that cross-modal retrieval works end-to-end. Flat shapes, one synthetic voice and plain video are an **easy** corpus, so 1.00 should not be read as accuracy on real photos, noisy recordings or long videos. Run it with `Backend/venv/bin/python Backend/benchmarks/media_benchmark.py --check Backend/benchmarks/baseline-media.json` (needs macOS `say` and ffmpeg).

Caveats for the text corpus: it is small and hand-written, so it shows that the model helps on paraphrases but does not predict accuracy on your own files. CI fails if the model-free benchmark regresses (`baseline-lexical.json`); re-run the model benchmark locally with:

```bash
Backend/venv/bin/python Backend/benchmarks/search_benchmark.py Backend/benchmarks/corpus.json \
  --mode model --check Backend/benchmarks/baseline-model.json
```

### Real-document check

Run on five real PDFs (264 pages: the bash manuals and research papers shipped in `/usr/share/doc/bash`) plus a 6-page scan degraded with rotation, noise, blur and JPEG compression, using 25 phrase queries taken from random pages:

| | Right file first | Right file in top 3 | Noisy scan found / right page |
|---|---|---|---|
| Multimodal | 24/25 (23/25 with the right page) | 25/25 | 6/6 / 6/6 |
| Apple Native | 13/25 | 24/25 | 6/6 / 6/6 |

Half of Native's top-1 misses on this corpus are sibling files with identical text (`bash.pdf` / `bashref.pdf` / `builtins.pdf`), which no ranker can separate.

**Other file types and languages.** The same method (25–30 nine-word or 14-character queries sampled from random files; right file ranked first) on more corpora: 60 Python standard-library modules, 60 real prose files (`.md`/`.rst`/`.txt` from installed packages), 35 generated Office files (`.docx`, `.xlsx`, `.pptx`) and 28 generated `.eml` emails, both built from that prose, and the macOS license text in 41 languages (`.rtf`, including Japanese, Chinese, Korean, Arabic, Hebrew, Hindi and Cyrillic). "Before" is Native ranking before it weighed full-text match strength.

| Corpus | Native before | Native now | Multimodal |
|---|---|---|---|
| PDF (5 files, 264 pages) | 10/25 | 13/25 | 24/25 |
| Source code | 19/25 | 24/25 | 24/25 |
| Prose (md/rst/txt) | 15/25 | 25/25 | 25/25 |
| Office (docx/xlsx/pptx) | 23/25 | 25/25 | 25/25 |
| Email (.eml) | 23/25 | 24/25 | 24/25 |
| 41 languages (.rtf) | – | 30/30 | 29/30 |

**Vague questions.** 12 paraphrased questions about the bash manuals ("make a script stop as soon as a command fails", "prevent a variable from being changed"). A question counts as answered if the hit's own PDF page, read back independently, contains a relevant keyword within the top 3: Multimodal 10/12, Native 9/12. Native's on-device sentence embedding is weaker at meaning than EmbeddingGemma 2, so expect it to lean on keywords.

**Messy folder.** A mixed folder of real files from every corpus plus junk (zero-byte and binary `.txt` files, corrupt PDF and DOCX, a 31 MB text file, a symlink loop, a 40-level-deep path, a Unicode filename, `.DS_Store`, an excluded `node_modules`): neither engine crashed or hung, both reported the same 5 unreadable files by name, indexed the Unicode-named and deeply nested files, ignored `node_modules`, and answered 29/30 queries. Files with no extension are not indexed by either engine.

The corpus runs also found real gaps that are now fixed: Multimodal ignored `.rtf`, `.rst` and 13 other text formats Native supports, and Native could not match CJK text mid-run.

These are query-by-quoted-text benchmarks on files from one machine, mostly English. They show the ranking change helps across formats, not how well either engine answers vague questions about your own files. Both engines report PDF page numbers.

## Privacy

Aether indexes and searches on your Mac. There is no cloud sync of your corpus and no analytics SDK. The first Multimodal model download uses Hugging Face Hub (public model weights only); after the weights are cached it runs with `HF_HUB_OFFLINE=1`. Apple Native makes no network requests.

### Search model migration

New installs use `google/embeddinggemma-2` with retrieval-specific query/document prompts. Existing indexes made with the older MiniLM model are detected automatically; the next index operation rebuilds the incompatible vector table. Until then, filename/content matching remains available. Images, audio, and video are embedded natively into the same 768-dimensional space, enabling text-to-media, media-to-media, and cross-modal related-file search.

## Support & Mac App Store Goal

Aether is free, open source (MIT), and ad-free. Right now `Aether-Apple-Native.dmg` is ad-hoc signed, so macOS requires a one-time Right-click → Open on first launch.

If Aether saves you time, you can help fund the **Apple Developer Program (\$99/year)** for official code signing, Apple notarization (zero Gatekeeper prompts), **Mac App Store** distribution, and a dedicated **Aether domain**:

- **Buy Me a Coffee:** [buymeacoffee.com/varadaraj2f](https://buymeacoffee.com/varadaraj2f)

## License

[MIT](LICENSE)

## Acknowledgments

- [sentence-transformers](https://www.sbert.net/) / `google/embeddinggemma-2`
- Apple `NaturalLanguage`, `Vision`, `PDFKit`, and `SQLite3` (Apple Native engine)
- [LanceDB](https://lancedb.github.io/lancedb/)
- RapidOCR / pypdf / pypdfium2 for extraction and OCR
