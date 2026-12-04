import math
import os
import re
import time
from datetime import datetime

from models import QUERY_PROMPT, get_model
from lance_store import db, db_lock

# Conservative synonym groups for lexical/path/snippet scoring only.
# Embeddings keep the raw query so expansion does not dilute semantics.
_SYNONYM_GROUPS = (
    ("invoice", "receipt", "bill", "expense"),
    ("meeting", "notes", "minutes", "agenda"),
    ("resume", "cv", "résumé"),
    ("photo", "image", "picture", "screenshot"),
    ("todo", "task", "checklist"),
    ("contract", "agreement"),
    ("tax", "return"),
    ("bug", "issue", "error"),
    ("docs", "documentation"),
)


def _build_synonym_map(groups):
    mapping = {}
    for group in groups:
        normalized = []
        seen = set()
        for raw in group:
            token = raw.casefold()
            if token and token not in seen:
                normalized.append(token)
                seen.add(token)
        for token in normalized:
            mapping[token] = tuple(other for other in normalized if other != token)
    return mapping


_SYNONYMS = _build_synonym_map(_SYNONYM_GROUPS)

_PATH_BOOST = 0.12
_RECENT_MAX_BOOST = 0.10
_FILENAME_COMPLETE_BONUS = 0.12
_CONTENT_WEIGHT = 0.25
_FILENAME_TOKEN_WEIGHT = 0.55
_FILENAME_PREFIX_WEIGHT = 0.30
_EXACT_WEIGHT = 2.0
_SEMANTIC_WEIGHT = 0.55
_MTIME_MAX_BOOST = 0.05
_RECENT_HALF_LIFE_DAYS = 14.0
_RRF_K = 60


def _match_snippet(content, query, length=140):
    """Prefer original query terms, then conservative synonyms, for snippet anchors."""
    content_lower = content.lower()
    query_tokens = _tokens(query)
    search_terms = []
    seen = set()
    for token in query_tokens:
        for candidate in (token, *_SYNONYMS.get(token, ())):
            if candidate not in seen:
                search_terms.append(candidate)
                seen.add(candidate)

    pos = -1
    for term in search_terms:
        pos = content_lower.find(term)
        if pos >= 0:
            break

    if pos < 0:
        return content[:length].replace("\n", " ")

    start = max(0, pos - 50)
    excerpt = content[start : start + length].replace("\n", " ")
    prefix = "…" if start > 0 else ""
    suffix = "…" if start + length < len(content) else ""
    return prefix + excerpt + suffix


def _path_in_folder(path, folder):
    folder = os.path.normpath(folder.rstrip(os.sep)) or folder
    path = os.path.normpath(path)
    return path == folder or path.startswith(folder + os.sep)


def _tokens(value):
    return re.findall(r"[\w]+", value.lower(), flags=re.UNICODE)


def _expand_tokens(tokens):
    """Expand query tokens with synonyms for keyword scoring only."""
    expanded = []
    seen = set()
    for token in tokens:
        if token not in seen:
            expanded.append(token)
            seen.add(token)
        for syn in _SYNONYMS.get(token, ()):
            if syn not in seen:
                expanded.append(syn)
                seen.add(syn)
    return expanded


def _metadata_timestamp(item):
    """Use existing metadata only; never stat result paths during ranking."""
    for key in ("mtime", "modified_at", "modified", "updated_at"):
        value = item.get(key)
        if isinstance(value, (int, float)):
            return float(value)
        if isinstance(value, str) and value:
            try:
                return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
            except ValueError:
                continue
    return None


def _synonym_set(token):
    return {token, *_SYNONYMS.get(token, ())}


def _path_segment_score(item, query_tokens):
    """Mild boost when query tokens match parent path tokens (not substrings)."""
    if not query_tokens:
        return 0.0
    path = item.get("path", "")
    parent = os.path.dirname(path)
    if not parent:
        return 0.0
    segment_tokens = set(_tokens(parent))
    if not segment_tokens:
        return 0.0

    hits = 0
    for token in query_tokens:
        candidates = _synonym_set(token)
        if any(
            any(
                seg == candidate
                or (len(candidate) >= 3 and seg.startswith(candidate))
                for seg in segment_tokens
            )
            for candidate in candidates
        ):
            hits += 1
    return _PATH_BOOST * (hits / len(query_tokens))


def _parse_recent_items(recent_items=None, recent_paths=None):
    """Normalize recent_items / legacy recent_paths into ranking records."""
    records = []
    seen = set()

    if isinstance(recent_items, list):
        for raw in recent_items:
            if not isinstance(raw, dict):
                continue
            path = raw.get("path")
            if not isinstance(path, str) or not path.strip():
                continue
            norm = os.path.normpath(path)
            if norm in seen:
                continue
            try:
                open_count = max(1, int(raw.get("open_count", 1) or 1))
            except (TypeError, ValueError):
                open_count = 1
            try:
                last_opened_at = float(raw.get("last_opened_at", 0) or 0)
            except (TypeError, ValueError):
                last_opened_at = 0.0
            if last_opened_at <= 0:
                last_opened_at = time.time()
            records.append(
                {
                    "path": norm,
                    "open_count": open_count,
                    "last_opened_at": last_opened_at,
                }
            )
            seen.add(norm)

    if not records and isinstance(recent_paths, list):
        now = time.time()
        for index, path in enumerate(recent_paths):
            if not isinstance(path, str) or not path.strip():
                continue
            norm = os.path.normpath(path)
            if norm in seen:
                continue
            records.append(
                {
                    "path": norm,
                    "open_count": 1,
                    "last_opened_at": now - float(index),
                }
            )
            seen.add(norm)

    return records


def _recent_path_score(item, recent_records, *, now=None):
    """Bounded decayed usage boost from open history."""
    if not recent_records:
        return 0.0
    path = os.path.normpath(item.get("path", ""))
    record = next((entry for entry in recent_records if entry["path"] == path), None)
    if record is None:
        return 0.0

    now = time.time() if now is None else now
    age_days = max(0.0, (now - float(record["last_opened_at"])) / 86400.0)
    half_life = _RECENT_HALF_LIFE_DAYS
    time_factor = 0.5 ** (age_days / half_life)
    count_factor = min(1.0, math.log1p(max(1, int(record["open_count"]))) / math.log1p(10))
    return _RECENT_MAX_BOOST * time_factor * (0.55 + 0.45 * count_factor)


def _token_satisfied(query_token, haystack_tokens, *, prefix=False):
    """True if query token or any synonym matches haystack tokens."""
    for candidate in _synonym_set(query_token):
        if candidate in haystack_tokens:
            return True
        if (
            prefix
            and len(candidate) >= 3
            and any(file_token.startswith(candidate) for file_token in haystack_tokens)
        ):
            return True
    return False


def _lexical_scores(item, query):
    query_normalized = query.strip().casefold()
    query_tokens = _tokens(query)
    file_name = (item.get("file_name") or os.path.basename(item.get("path", ""))).casefold()
    stem = os.path.splitext(file_name)[0]
    file_tokens = _tokens(stem)
    content_tokens = set(_tokens(item.get("content", "")))

    content = (item.get("content") or "").casefold()
    phrase = 1.0 if len(query_tokens) > 1 and query_normalized and query_normalized in content else 0.0
    exact = 1.0 if query_normalized and query_normalized in (file_name, stem) else 0.0
    if query_tokens:
        token_matches = sum(
            1 for query_token in query_tokens
            if _token_satisfied(query_token, file_tokens)
        ) / len(query_tokens)
        prefix_matches = sum(
            1 for query_token in query_tokens
            if _token_satisfied(query_token, file_tokens, prefix=True)
        ) / len(query_tokens)
        content_matches = sum(
            1 for query_token in query_tokens
            if _token_satisfied(query_token, content_tokens)
        ) / len(query_tokens)
        complete_bonus = _FILENAME_COMPLETE_BONUS if token_matches >= 1.0 else 0.0
    else:
        token_matches = prefix_matches = content_matches = 0.0
        complete_bonus = 0.0

    # Exact filename/stem dominates. Complete token coverage outranks prefixes.
    filename_score = (
        (token_matches * _FILENAME_TOKEN_WEIGHT)
        + (prefix_matches * _FILENAME_PREFIX_WEIGHT)
        + complete_bonus
    )
    content_score = content_matches * _CONTENT_WEIGHT
    return exact + phrase, filename_score, content_score


def _parse_search_query(raw_query):
    """Parse inline search operators (kind:, in:, after:, \"phrase\") from a query."""
    remaining = raw_query
    phrases = []

    def _collect_phrase(match):
        phrase = match.group(1).strip().lower()
        if phrase:
            phrases.append(phrase)
        return " "

    remaining = re.sub(r'"([^"]+)"', _collect_phrase, remaining)

    kind = None
    in_folder = None
    after_ts = None
    terms = []

    for token in remaining.split():
        lower = token.lower()
        if lower.startswith("kind:") and len(lower) > 5:
            kind = lower[5:]
        elif lower.startswith("in:") and len(lower) > 3:
            in_folder = lower[3:]
        elif lower.startswith("after:") and len(lower) > 6:
            date_str = lower[6:]
            try:
                after_ts = datetime.strptime(date_str, "%Y-%m-%d").timestamp()
            except ValueError:
                pass
        else:
            terms.append(token)

    clean_query = " ".join([*terms, *phrases]).strip()
    return {
        "clean_query": clean_query,
        "kind": kind,
        "in_folder": in_folder,
        "after_ts": after_ts,
        "exact_phrases": phrases,
    }


def search(query, folder=None, recent_paths=None, recent_items=None, file_type=None):
    spec = _parse_search_query(query)
    effective_query = spec["clean_query"] or query
    model = get_model()
    # Embed the cleaned query (operators stripped) so operator syntax doesn't dilute semantics.
    vector = model.encode(
        effective_query,
        prompt_name=QUERY_PROMPT,
        show_progress_bar=False,
    ).tolist()
    query_tokens = _tokens(effective_query)
    recent_records = _parse_recent_items(recent_items=recent_items, recent_paths=recent_paths)
    now = time.time()

    # Lock only the LanceDB read itself. Index extraction/embedding happens
    # concurrently, and search waits only for a short table mutation.
    with db_lock:
        if "documents" not in db.table_names():
            return []
        table = db.open_table("documents")
        try:
            results = table.search(vector).limit(100).to_list()
        except Exception:
            # An index created by an older Aether release may still contain
            # 384-dim MiniLM vectors. Keep filename/content search usable until
            # the user reindexes, instead of surfacing a backend error.
            try:
                results = table.to_arrow().to_pylist()
                for item in results:
                    item["_distance"] = 0.0
            except Exception:
                return []

        # Keep lexical retrieval independent from the semantic candidate pool.
        # LanceDB's FTS index is optional in existing installations, so use a
        # bounded local lexical pass as a compatibility fallback. This is only
        # used to discover candidates; final scoring remains file-level below.
        lexical_rows = []
        try:
            lexical_rows = table.to_arrow().to_pylist()
        except Exception:
            lexical_rows = []

    _TYPE_GROUPS = {
        "docs": {"pdf", "docx", "pages", "xlsx", "pptx", "txt", "md", "rtf", "eml"},
        "code": {"py", "swift", "js", "ts", "tsx", "jsx", "html", "css", "rs", "go", "java", "kt", "c", "cpp", "h", "hpp", "m", "mm", "rb", "php", "sh", "yaml", "yml", "toml", "xml", "sql", "r", "scala", "vue", "svelte", "json", "md", "txt"},
        "data": {"csv", "log", "json", "tsv", "parquet"},
        "images": {"png", "jpg", "jpeg", "gif", "webp", "bmp", "tif", "tiff", "heic"},
    }

    def matches_filters(item):
        ext = os.path.splitext(item.get("file_name") or item.get("path", ""))[1].lower().lstrip(".")
        if file_type and file_type != "all":
            if ext not in _TYPE_GROUPS.get(file_type, set()):
                return False
        kind_filter = spec["kind"]
        if kind_filter:
            if kind_filter in _TYPE_GROUPS:
                if ext not in _TYPE_GROUPS[kind_filter]:
                    return False
            elif ext != kind_filter:
                return False
        in_folder = spec["in_folder"]
        if in_folder:
            path_lower = (item.get("path") or "").lower()
            if f"/{in_folder}" not in path_lower:
                return False
        after_ts = spec["after_ts"]
        if after_ts is not None:
            ts = _metadata_timestamp(item)
            if ts is None or ts < after_ts:
                return False
        phrases = spec["exact_phrases"]
        if phrases:
            hay_content = (item.get("content") or "").lower()
            hay_name = (item.get("file_name") or "").lower()
            if not all(p in hay_content or p in hay_name for p in phrases):
                return False
        return True

    if lexical_rows:
        lexical_rows = [
            item for item in lexical_rows
            if (not folder or _path_in_folder(item.get("path", ""), folder))
            and matches_filters(item)
        ]
        lexical_rows.sort(
            key=lambda item: (
                -sum(_token_satisfied(token, set(_tokens(item.get("content", ""))))
                    for token in query_tokens),
                -_lexical_scores(item, effective_query)[0],
                item.get("path", ""),
                item.get("chunk_id", 0),
            )
        )
        semantic_keys = {(item.get("path"), item.get("chunk_id")) for item in results}
        for item in lexical_rows[:200]:
            key = (item.get("path"), item.get("chunk_id"))
            if key not in semantic_keys:
                item["_distance"] = 1.0
                results.append(item)

    semantic_rank = {
        (item.get("path"), item.get("chunk_id")): index
        for index, item in enumerate(results[:100], 1)
    }
    lexical_rank = {}
    for index, item in enumerate(lexical_rows[:200], 1):
        lexical_rank[(item.get("path"), item.get("chunk_id"))] = index

    for item in results:
        distance = max(float(item.get("_distance", 0) or 0), 0.0)
        semantic_score = 1 / (distance + 1)
        # Keyword path uses synonym satisfaction; embedding query stays raw.
        exact_score, filename_score, content_score = _lexical_scores(item, effective_query)
        path_score = _path_segment_score(item, query_tokens)
        recent_score = _recent_path_score(item, recent_records, now=now)
        keyword_score = exact_score + filename_score + content_score + path_score

        item["semantic_score"] = semantic_score
        item["keyword_score"] = keyword_score
        item["path_score"] = path_score
        item["recent_score"] = recent_score
        key = (item.get("path"), item.get("chunk_id"))
        rrf = 0.0
        if lexical_rows and key in semantic_rank:
            rrf += 1.0 / (_RRF_K + semantic_rank[key])
        if lexical_rows and key in lexical_rank:
            rrf += 1.0 / (_RRF_K + lexical_rank[key])
        item["rrf_score"] = rrf
        item["final_score"] = (
            (exact_score * _EXACT_WEIGHT)
            + filename_score
            + content_score
            + path_score
            + recent_score
            + (semantic_score * _SEMANTIC_WEIGHT)
            + (rrf * 0.5)
        )
        item["match_snippet"] = _match_snippet(item.get("content", ""), effective_query)

    timestamps = [_metadata_timestamp(item) for item in results]
    timestamps = [value for value in timestamps if value is not None]
    if timestamps:
        newest = max(timestamps)
        thirty_days = 30 * 24 * 60 * 60
        for item in results:
            timestamp = _metadata_timestamp(item)
            if timestamp is not None:
                age = max(0.0, newest - timestamp)
                item["recency_score"] = _MTIME_MAX_BOOST * max(0.0, 1.0 - (age / thirty_days))
                item["final_score"] += item["recency_score"]

    results = [
        item for item in results
        if (not folder or _path_in_folder(item.get("path", ""), folder))
        and matches_filters(item)
    ]

    seen_files = {}
    for item in results:
        path = item["path"]
        if path not in seen_files or item["final_score"] > seen_files[path]["final_score"]:
            seen_files[path] = item

    return sorted(
        seen_files.values(),
        key=lambda item: (-item["final_score"], item.get("path", ""), item.get("chunk_id", 0)),
    )
