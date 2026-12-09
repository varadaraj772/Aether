import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { disable as disableAutostart, enable as enableAutostart, isEnabled as isAutostartEnabled } from "@tauri-apps/plugin-autostart";
import { readText, writeText } from "@tauri-apps/plugin-clipboard-manager";

interface SearchResult {
  kind: "file" | "app" | "utility" | "clipboard";
  path: string;
  file_name: string;
  content?: string;
}

interface WindowsAppEntry {
  name: string;
  path: string;
}

interface ConfigPayload {
  folders: string[];
  excluded_dir_names?: string[];
}

const CLIPBOARD_STORAGE_KEY = "aether_clipboard_history_v1";
const MAX_CLIPBOARD_ITEMS = 100;
const QUICK_CHIPS = ["kind:pdf", "kind:code", "kind:images", "cb", "24 * 18", "100 km to mi"];

const searchInput = document.getElementById("search-input") as HTMLInputElement;
const clearBtn = document.getElementById("clear-btn") as HTMLButtonElement;
const modelBadge = document.getElementById("model-badge") as HTMLSpanElement;
const modelBadgeText = document.getElementById("model-badge-text") as HTMLSpanElement;
const resultsPane = document.getElementById("results-pane") as HTMLElement;
const previewPane = document.getElementById("preview-pane") as HTMLElement;
const statusText = document.getElementById("status-text") as HTMLSpanElement;
const foldersDrawer = document.getElementById("folders-drawer") as HTMLElement;
const foldersList = document.getElementById("folders-list") as HTMLUListElement;
const excludesInput = document.getElementById("excludes-input") as HTMLInputElement;
const autostartToggle = document.getElementById("autostart-toggle") as HTMLInputElement;

let results: SearchResult[] = [];
let selectedIndex = -1;
let folders: string[] = [];
let windowsApps: WindowsAppEntry[] = [];
let clipboardHistory: string[] = loadClipboardHistory();
let lastClipboardText = clipboardHistory[0] ?? "";
let searchTimer: number | undefined;
let searchToken = 0;

async function rpc<T>(cmd: string, args: Record<string, unknown> = {}): Promise<T> {
  return invoke<T>("rpc_call", { cmd, args });
}

function loadClipboardHistory(): string[] {
  try {
    const raw = localStorage.getItem(CLIPBOARD_STORAGE_KEY);
    if (!raw) return [];
    const parsed = JSON.parse(raw);
    return Array.isArray(parsed) ? parsed.filter((x): x is string => typeof x === "string") : [];
  } catch {
    return [];
  }
}

function saveClipboardHistory() {
  try {
    localStorage.setItem(CLIPBOARD_STORAGE_KEY, JSON.stringify(clipboardHistory.slice(0, MAX_CLIPBOARD_ITEMS)));
  } catch {
    // Ignore storage quota errors.
  }
}

function startClipboardMonitor() {
  window.setInterval(async () => {
    try {
      const text = (await readText())?.trim();
      if (!text || text === lastClipboardText) return;
      lastClipboardText = text;
      clipboardHistory = [text, ...clipboardHistory.filter((item) => item !== text)].slice(0, MAX_CLIPBOARD_ITEMS);
      saveClipboardHistory();
    } catch {
      // Clipboard may contain non-text content.
    }
  }, 1500);
}

// Safe arithmetic parser (+, -, *, /, %, ^, parentheses) without eval().
function evaluateMath(expr: string): number | null {
  const cleaned = expr.replace(/\s+/g, "");
  if (!cleaned || !/^[0-9+\-*/%^().]+$/.test(cleaned)) return null;
  if (!/[+\-*/%^]/.test(cleaned)) return null;

  let pos = 0;
  function parseExpr(): number {
    let left = parseTerm();
    while (pos < cleaned.length && (cleaned[pos] === "+" || cleaned[pos] === "-")) {
      const op = cleaned[pos++];
      const right = parseTerm();
      left = op === "+" ? left + right : left - right;
    }
    return left;
  }
  function parseTerm(): number {
    let left = parsePower();
    while (pos < cleaned.length && (cleaned[pos] === "*" || cleaned[pos] === "/" || cleaned[pos] === "%")) {
      const op = cleaned[pos++];
      const right = parsePower();
      if (op === "*") left *= right;
      else if (op === "/") left /= right;
      else left %= right;
    }
    return left;
  }
  function parsePower(): number {
    const base = parseFactor();
    if (pos < cleaned.length && cleaned[pos] === "^") {
      pos++;
      return Math.pow(base, parsePower());
    }
    return base;
  }
  function parseFactor(): number {
    if (cleaned[pos] === "-") {
      pos++;
      return -parseFactor();
    }
    if (cleaned[pos] === "+") {
      pos++;
      return parseFactor();
    }
    if (cleaned[pos] === "(") {
      pos++;
      const val = parseExpr();
      if (cleaned[pos] !== ")") throw new Error("Unmatched paren");
      pos++;
      return val;
    }
    const start = pos;
    while (pos < cleaned.length && /[0-9.]/.test(cleaned[pos])) pos++;
    if (start === pos) throw new Error("Expected number");
    const num = Number(cleaned.slice(start, pos));
    if (!Number.isFinite(num)) throw new Error("Invalid number");
    return num;
  }

  try {
    const value = parseExpr();
    if (pos !== cleaned.length || !Number.isFinite(value)) return null;
    return value;
  } catch {
    return null;
  }
}

function evaluateUnitConversion(query: string): string | null {
  const match = query.trim().match(/^(-?\d+(?:\.\d+)?)\s*([a-zA-Z]+)\s+(?:to|in)\s+([a-zA-Z]+)$/i);
  if (!match) return null;
  const val = Number(match[1]);
  const from = match[2].toLowerCase();
  const to = match[3].toLowerCase();
  if (!Number.isFinite(val)) return null;

  if (from === "c" && to === "f") return `${val} °C = ${((val * 9) / 5 + 32).toFixed(2)} °F`;
  if (from === "f" && to === "c") return `${val} °F = ${(((val - 32) * 5) / 9).toFixed(2)} °C`;

  const linear: Record<string, Record<string, number>> = {
    km: { mi: 0.621371, m: 1000 },
    mi: { km: 1.60934, m: 1609.34 },
    m: { ft: 3.28084, km: 0.001 },
    ft: { m: 0.3048 },
    kg: { lb: 2.20462, lbs: 2.20462, g: 1000 },
    lb: { kg: 0.453592 },
    lbs: { kg: 0.453592 },
    mb: { gb: 1 / 1024, kb: 1024 },
    gb: { mb: 1024, tb: 1 / 1024 },
    tb: { gb: 1024 },
  };
  const factor = linear[from]?.[to];
  if (!factor) return null;
  const out = val * factor;
  return `${val} ${from} = ${Number.isInteger(out) ? out : out.toFixed(4).replace(/\.?0+$/, "")} ${to}`;
}

function badgeForItem(item: SearchResult): { label: string; cls: string } {
  if (item.kind === "app") return { label: "APP", cls: "type-app" };
  if (item.kind === "utility") return { label: "CALC", cls: "type-util" };
  if (item.kind === "clipboard") return { label: "CLIP", cls: "type-clip" };

  const ext = item.file_name.split(".").pop()?.toLowerCase() ?? "";
  if (ext === "pdf") return { label: "PDF", cls: "type-pdf" };
  if (["doc", "docx", "rtf", "md", "txt"].includes(ext)) return { label: ext.toUpperCase(), cls: "type-doc" };
  if (["xls", "xlsx", "csv"].includes(ext)) return { label: ext.toUpperCase(), cls: "type-xls" };
  if (["ppt", "pptx"].includes(ext)) return { label: "PPT", cls: "type-ppt" };
  if (["png", "jpg", "jpeg", "webp", "gif", "bmp", "tif", "tiff"].includes(ext)) return { label: "IMG", cls: "type-img" };
  if (["mp3", "wav", "flac", "m4a", "aac", "ogg", "mp4", "mov", "mkv", "webm"].includes(ext)) {
    return { label: ext.toUpperCase(), cls: "type-media" };
  }
  if (["py", "ts", "tsx", "js", "jsx", "rs", "go", "swift", "java", "c", "cpp", "json", "html", "css", "sql"].includes(ext)) {
    return { label: ext.toUpperCase(), cls: "type-code" };
  }
  return { label: ext ? ext.slice(0, 4).toUpperCase() : "FILE", cls: "type-file" };
}

function setModelBadge(text: string, state: "muted" | "ready" | "error") {
  modelBadgeText.textContent = text;
  modelBadge.className = `badge badge-${state}`;
}

async function initBackend() {
  try {
    windowsApps = await invoke<WindowsAppEntry[]>("list_windows_apps");
  } catch {
    windowsApps = [];
  }
  try {
    autostartToggle.checked = await isAutostartEnabled();
  } catch {
    autostartToggle.checked = false;
  }

  try {
    setModelBadge("Loading model...", "muted");
    await rpc("ping");
    await loadConfig();
    await rpc("warmup");
    setModelBadge("Ready", "ready");
    statusText.textContent = `${folders.length} folder(s) · ${windowsApps.length} app(s)`;
  } catch (err) {
    setModelBadge("Retry", "error");
    statusText.textContent = String(err);
  }
}

async function loadConfig() {
  const cfg = await rpc<ConfigPayload>("load_config");
  folders = cfg.folders ?? [];
  if (cfg.excluded_dir_names) {
    excludesInput.value = cfg.excluded_dir_names.join(", ");
  }
  renderFolders();
}

function renderFolders() {
  foldersList.innerHTML = "";
  if (folders.length === 0) {
    const li = document.createElement("li");
    li.className = "idle-panel";
    li.textContent = "No folders added yet. Click + Add Folder to start indexing.";
    foldersList.appendChild(li);
    return;
  }
  for (const folder of folders) {
    const li = document.createElement("li");
    li.className = "folder-row";
    const span = document.createElement("span");
    span.className = "folder-path";
    span.textContent = folder;
    const actions = document.createElement("div");
    actions.className = "preview-actions";

    const indexBtn = document.createElement("button");
    indexBtn.textContent = "Index";
    indexBtn.onclick = () => void indexFolder(folder);

    const removeBtn = document.createElement("button");
    removeBtn.textContent = "Remove";
    removeBtn.onclick = async () => {
      await rpc("remove_folder", { folder });
      await rpc("delete_folder", { folder });
      await loadConfig();
    };

    actions.append(indexBtn, removeBtn);
    li.append(span, actions);
    foldersList.appendChild(li);
  }
}

async function pollIndexUntilDone(): Promise<void> {
  while (true) {
    const status = await rpc<{ active: boolean; done: boolean; error?: string }>("index_status");
    if (status.done) {
      if (status.error) {
        throw new Error(status.error);
      }
      return;
    }
    await new Promise((resolve) => window.setTimeout(resolve, 400));
  }
}

async function indexFolder(folder: string) {
  statusText.textContent = `Indexing ${folder}...`;
  try {
    await rpc("index_folder", { folder, force: false });
    await pollIndexUntilDone();
    statusText.textContent = `Indexed ${folder}`;
  } catch (err) {
    statusText.textContent = `Index error: ${String(err)}`;
  }
}

function renderEmptyPreview() {
  previewPane.innerHTML = `
    <div class="preview-empty">
      <div class="preview-empty-icon">
        <svg viewBox="0 0 24 24" width="24" height="24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M14.5 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7.5L14.5 2z"/><polyline points="14 2 14 8 20 8"/></svg>
      </div>
      <p class="preview-empty-title">No item selected</p>
      <p class="preview-empty-sub">Choose a search result on the left to inspect its extracted content or open it directly.</p>
    </div>
  `;
}

function renderResults() {
  resultsPane.innerHTML = "";
  const query = searchInput.value.trim();
  clearBtn.classList.toggle("hidden", query.length === 0);

  if (results.length === 0) {
    if (!query) {
      const panel = document.createElement("div");
      panel.className = "idle-panel";
      const heading = document.createElement("p");
      heading.className = "idle-heading";
      heading.textContent = "Try searching";
      const grid = document.createElement("div");
      grid.className = "chip-grid";
      for (const chipText of QUICK_CHIPS) {
        const chip = document.createElement("button");
        chip.type = "button";
        chip.className = "query-chip";
        chip.textContent = chipText;
        chip.onclick = () => {
          searchInput.value = chipText;
          searchInput.focus();
          void runSearch(chipText);
        };
        grid.appendChild(chip);
      }
      panel.append(heading, grid);
      resultsPane.appendChild(panel);
    } else {
      const empty = document.createElement("div");
      empty.className = "idle-panel";
      empty.textContent = "No matching files found.";
      resultsPane.appendChild(empty);
    }
    renderEmptyPreview();
    return;
  }

  results.forEach((item, idx) => {
    const row = document.createElement("div");
    row.className = `result-item${idx === selectedIndex ? " selected" : ""}`;
    row.onclick = () => void selectResult(idx);
    row.ondblclick = () => void activateResult(item);

    const badge = badgeForItem(item);
    const pill = document.createElement("div");
    pill.className = `type-pill ${badge.cls}`;
    pill.textContent = badge.label;

    const meta = document.createElement("div");
    meta.className = "result-meta";

    const title = document.createElement("div");
    title.className = "result-title";
    title.textContent = item.file_name;

    const path = document.createElement("div");
    path.className = "result-path";
    path.textContent = item.path;

    meta.append(title, path);
    if (item.content) {
      const snippet = document.createElement("div");
      snippet.className = "result-snippet";
      snippet.textContent = item.content;
      meta.appendChild(snippet);
    }

    row.append(pill, meta);
    resultsPane.appendChild(row);
    if (idx === selectedIndex) {
      row.scrollIntoView({ block: "nearest" });
    }
  });
}

async function activateResult(item: SearchResult) {
  if (item.kind === "utility" || item.kind === "clipboard") {
    await writeText(item.content ?? item.file_name);
    statusText.textContent = "Copied to clipboard";
    void invoke("hide_window");
    return;
  }
  await invoke("open_file", { path: item.path });
}

async function selectResult(idx: number) {
  selectedIndex = idx;
  renderResults();
  const item = results[idx];
  if (!item) return;

  previewPane.innerHTML = "";
  const header = document.createElement("div");
  header.className = "preview-header";

  const titleWrap = document.createElement("div");
  titleWrap.className = "preview-title-wrap";
  const title = document.createElement("div");
  title.className = "preview-title";
  title.textContent = item.file_name;
  const sub = document.createElement("div");
  sub.className = "preview-subpath";
  sub.textContent = item.path;
  titleWrap.append(title, sub);

  const actions = document.createElement("div");
  actions.className = "preview-actions";

  const openBtn = document.createElement("button");
  openBtn.className = "btn-primary";
  openBtn.textContent = item.kind === "utility" || item.kind === "clipboard" ? "Copy" : "Open";
  openBtn.onclick = () => void activateResult(item);
  actions.append(openBtn);

  if (item.kind === "file" || item.kind === "app") {
    const explorerBtn = document.createElement("button");
    explorerBtn.textContent = "Explorer";
    explorerBtn.onclick = () => void invoke("reveal_in_explorer", { path: item.path });
    actions.append(explorerBtn);
  }

  header.append(titleWrap, actions);
  const body = document.createElement("pre");
  body.className = "preview-body";
  body.textContent = item.content ?? (item.kind === "file" ? "Loading preview..." : item.path);
  previewPane.append(header, body);

  if (item.kind === "file") {
    try {
      const res = await rpc<{ content?: string }>("preview", { path: item.path });
      if (res.content) {
        body.textContent = res.content;
      }
    } catch {
      // Keep snippet fallback if preview fails.
    }
  }
}

async function runSearch(query: string) {
  const token = ++searchToken;
  const q = query.trim();
  if (!q) {
    results = [];
    selectedIndex = -1;
    renderResults();
    return;
  }

  if (q.toLowerCase() === "cb" || q.toLowerCase().startsWith("cb ")) {
    const needle = q.slice(2).trim().toLowerCase();
    const filtered = clipboardHistory.filter((entry) => !needle || entry.toLowerCase().includes(needle));
    results = filtered.map((entry, i) => ({
      kind: "clipboard",
      file_name: entry.split(/\r?\n/)[0].slice(0, 70) || `Clipboard #${i + 1}`,
      path: "Clipboard History · Enter to copy",
      content: entry,
    }));
    selectedIndex = results.length > 0 ? 0 : -1;
    renderResults();
    if (selectedIndex >= 0) void selectResult(0);
    statusText.textContent = `${results.length} clipboard item(s)`;
    return;
  }

  const instantResults: SearchResult[] = [];

  const conv = evaluateUnitConversion(q);
  if (conv) {
    instantResults.push({
      kind: "utility",
      file_name: conv,
      path: "Unit Converter · Enter to copy",
      content: conv.split("=")[1]?.trim() ?? conv,
    });
  } else {
    const mathVal = evaluateMath(q);
    if (mathVal !== null) {
      const formatted = Number.isInteger(mathVal) ? String(mathVal) : mathVal.toFixed(6).replace(/\.?0+$/, "");
      instantResults.push({
        kind: "utility",
        file_name: `= ${formatted}`,
        path: "Calculator · Enter to copy",
        content: formatted,
      });
    }
  }

  const lowerQ = q.toLowerCase();
  const appMatches = windowsApps
    .filter((app) => app.name.toLowerCase().includes(lowerQ))
    .slice(0, 4)
    .map<SearchResult>((app) => ({
      kind: "app",
      file_name: app.name,
      path: app.path,
      content: `Windows Start Menu App\n${app.path}`,
    }));
  instantResults.push(...appMatches);

  try {
    const data = await rpc<Array<{ path: string; file_name: string; content?: string }>>("search", {
      query: q,
      limit: 25,
    });
    if (token !== searchToken) return;
    const fileResults: SearchResult[] = (Array.isArray(data) ? data : []).map((r) => ({
      kind: "file",
      path: r.path,
      file_name: r.file_name,
      content: r.content,
    }));
    results = [...instantResults, ...fileResults];
    selectedIndex = results.length > 0 ? 0 : -1;
    renderResults();
    if (selectedIndex >= 0) void selectResult(0);
    statusText.textContent = `${results.length} result(s)`;
  } catch (err) {
    if (token !== searchToken) return;
    results = instantResults;
    selectedIndex = results.length > 0 ? 0 : -1;
    renderResults();
    statusText.textContent = `Search error: ${String(err)}`;
  }
}

searchInput.addEventListener("input", () => {
  window.clearTimeout(searchTimer);
  searchTimer = window.setTimeout(() => void runSearch(searchInput.value), 140);
});

clearBtn.addEventListener("click", () => {
  searchInput.value = "";
  searchInput.focus();
  void runSearch("");
});

window.addEventListener("keydown", (event) => {
  if (event.key === "Escape") {
    if (!foldersDrawer.classList.contains("hidden")) {
      foldersDrawer.classList.add("hidden");
    } else {
      void invoke("hide_window");
    }
    return;
  }
  if (event.key === "ArrowDown" && results.length > 0) {
    event.preventDefault();
    void selectResult(Math.min(results.length - 1, selectedIndex + 1));
  } else if (event.key === "ArrowUp" && results.length > 0) {
    event.preventDefault();
    void selectResult(Math.max(0, selectedIndex - 1));
  } else if (event.key === "Enter" && selectedIndex >= 0) {
    const item = results[selectedIndex];
    if (!item) return;
    if ((event.ctrlKey || event.metaKey) && (item.kind === "file" || item.kind === "app")) {
      void invoke("reveal_in_explorer", { path: item.path });
    } else {
      void activateResult(item);
    }
  }
});

modelBadge.addEventListener("click", async () => {
  if (!modelBadge.classList.contains("badge-error")) return;
  await invoke("restart_backend");
  await initBackend();
});

autostartToggle.addEventListener("change", async () => {
  try {
    if (autostartToggle.checked) {
      await enableAutostart();
    } else {
      await disableAutostart();
    }
  } catch (err) {
    statusText.textContent = `Autostart error: ${String(err)}`;
    autostartToggle.checked = !autostartToggle.checked;
  }
});

document.getElementById("folders-btn")?.addEventListener("click", () => {
  foldersDrawer.classList.toggle("hidden");
});

document.getElementById("close-folders-btn")?.addEventListener("click", () => {
  foldersDrawer.classList.add("hidden");
});

document.getElementById("add-folder-btn")?.addEventListener("click", async () => {
  const picked = await invoke<string | null>("pick_folder");
  if (!picked) return;
  await rpc("save_folder", { folder: picked });
  await loadConfig();
  await indexFolder(picked);
});

document.getElementById("index-all-btn")?.addEventListener("click", async () => {
  if (folders.length === 0) {
    statusText.textContent = "Add at least one folder first.";
    return;
  }
  statusText.textContent = "Indexing all folders...";
  try {
    await rpc("index_all", { folders, force: false });
    await pollIndexUntilDone();
    statusText.textContent = "Indexing complete";
  } catch (err) {
    statusText.textContent = `Index error: ${String(err)}`;
  }
});

document.getElementById("setup-backend-btn")?.addEventListener("click", async () => {
  setModelBadge("Installing...", "muted");
  statusText.textContent = "Setting up Python backend (~2 GB on first run)...";
  try {
    await invoke<string>("setup_python_backend");
    await invoke("restart_backend");
    await initBackend();
  } catch (err) {
    setModelBadge("Retry", "error");
    statusText.textContent = String(err);
  }
});

document.getElementById("save-excludes-btn")?.addEventListener("click", async () => {
  const names = excludesInput.value
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
  await rpc("save_excluded_dirs", { names });
  statusText.textContent = "Saved excluded folder names";
});

void listen<string>("model-progress", (event) => {
  if (event.payload === "downloading") setModelBadge("Downloading...", "muted");
  else if (event.payload === "loading") setModelBadge("Loading...", "muted");
  else if (event.payload === "ready") setModelBadge("Ready", "ready");
});

void listen<{ current?: number; total?: number; file?: string }>("index-progress", (event) => {
  const { current = 0, total = 0, file = "" } = event.payload;
  statusText.textContent = `Indexing ${current}/${total}${file ? ` · ${file}` : ""}`;
});

void listen("backend-terminated", () => {
  setModelBadge("Retry", "error");
  statusText.textContent = "Python backend stopped — click Retry or Setup Backend.";
});

void listen("focus-search", () => {
  searchInput.focus();
  searchInput.select();
});

renderResults();
startClipboardMonitor();
void initBackend();
