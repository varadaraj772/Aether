"""Search quality benchmark with per-category metrics and baseline checks.

Fixture format (see corpus.json / sample.json):
  {"documents": [{"path", "file_name", "content", "relpath"?}],
   "queries":   [{"query", "relevant": [path, ...], "category"?}]}

Modes
  lexical  Model-free; scores documents with the backend's lexical primitives.
           Runs in CI. Semantic-category queries are reported but expected to
           be weak, because lexical matching cannot bridge paraphrases.
  model    End-to-end: writes the documents to a temporary folder, indexes them
           with the real embedding model and LanceDB, and calls search.search().
           Needs the cached google/embeddinggemma-2 snapshot.

Usage
  python benchmarks/search_benchmark.py benchmarks/corpus.json --mode lexical
  python benchmarks/search_benchmark.py benchmarks/corpus.json --mode model --write-baseline benchmarks/baseline-model.json
  python benchmarks/search_benchmark.py benchmarks/corpus.json --mode lexical --check benchmarks/baseline-lexical.json
"""
import argparse
import json
import math
import os
import sys
import tempfile
import types
from pathlib import Path

BACKEND = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BACKEND))
try:
    import lancedb  # noqa: F401
except ImportError:
    sys.modules["lancedb"] = types.SimpleNamespace(connect=lambda _path: object())

TOLERANCE = 0.02


def metrics(results, relevant, cutoff=10):
    relevant = set(relevant)
    ranked = [item["path"] for item in results[:cutoff]]
    hits = [path for path in ranked if path in relevant]
    recall = len(set(hits)) / len(relevant) if relevant else 1.0
    mrr = 0.0
    for index, path in enumerate(ranked, 1):
        if path in relevant:
            mrr = 1.0 / index
            break
    dcg = sum((1.0 / math.log2(index + 2)) for index, path in enumerate(ranked) if path in relevant)
    ideal = sum((1.0 / math.log2(index + 2)) for index in range(min(cutoff, len(relevant))))
    return recall, mrr, (dcg / ideal if ideal else 1.0)


def _lexical_ranker(fixture):
    from search import _lexical_scores

    documents = fixture["documents"]

    def rank(query):
        return sorted(documents, key=lambda item: (-sum(_lexical_scores(item, query)), item["path"]))

    return rank, lambda: None


def _model_ranker(fixture):
    """Index the fixture with the real model and rank through search.search()."""
    tmp = tempfile.TemporaryDirectory(prefix="aether-bench-")
    root = Path(tmp.name).resolve()
    os.environ["AETHER_DIR"] = str(root / "state")
    os.environ.pop("AETHER_TEST_FAKE_MODEL", None)
    for document in fixture["documents"]:
        target = root / "corpus" / document.get("relpath", document["file_name"])
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(document["content"], encoding="utf-8")
    import indexer
    import search as search_module

    corpus = str(root / "corpus")
    indexer.build_index(corpus, force=True)
    prefix = str(root / "corpus")

    def rank(query):
        results = search_module.search(query)
        return [{"path": "/corpus" + item["path"][len(prefix):]} for item in results if item["path"].startswith(prefix)]

    return rank, tmp.cleanup


def run(fixture, mode="lexical"):
    rank, cleanup = (_model_ranker if mode == "model" else _lexical_ranker)(fixture)
    try:
        per_category = {}
        for case in fixture["queries"]:
            values = metrics(rank(case["query"]), case.get("relevant", []))
            per_category.setdefault(case.get("category", "all"), []).append(values)
    finally:
        cleanup()

    def mean(rows):
        n = max(1, len(rows))
        return {
            "queries": len(rows),
            "recall@10": round(sum(r[0] for r in rows) / n, 4),
            "mrr": round(sum(r[1] for r in rows) / n, 4),
            "ndcg@10": round(sum(r[2] for r in rows) / n, 4),
        }

    every = [row for rows in per_category.values() for row in rows]
    return {
        "mode": mode,
        "overall": mean(every),
        "categories": {name: mean(rows) for name, rows in sorted(per_category.items())},
    }


def compare(result, baseline, tolerance=TOLERANCE):
    """Return a list of regressions (metric dropped by more than ``tolerance``)."""
    problems = []
    scopes = [("overall", result["overall"], baseline["overall"])]
    for name, base in baseline.get("categories", {}).items():
        if name in result["categories"]:
            scopes.append((name, result["categories"][name], base))
        else:
            problems.append(f"{name}: category missing from this run")
    for name, current, base in scopes:
        for key in ("recall@10", "mrr", "ndcg@10"):
            if current[key] < base[key] - tolerance:
                problems.append(f"{name}.{key}: {current[key]:.3f} < baseline {base[key]:.3f}")
    return problems


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("fixture")
    parser.add_argument("--mode", choices=["lexical", "model"], default="lexical")
    parser.add_argument("--check", help="baseline JSON; exit 1 on regression")
    parser.add_argument("--write-baseline", help="write this run as the baseline")
    parser.add_argument("--tolerance", type=float, default=TOLERANCE)
    args = parser.parse_args()
    with open(args.fixture, encoding="utf-8") as handle:
        result = run(json.load(handle), args.mode)
    print(json.dumps(result, indent=2, sort_keys=True))
    if args.write_baseline:
        Path(args.write_baseline).write_text(json.dumps(result, indent=2, sort_keys=True) + "\n")
    if args.check:
        baseline = json.loads(Path(args.check).read_text())
        problems = compare(result, baseline, args.tolerance)
        if problems:
            print("REGRESSION:\n  " + "\n  ".join(problems), file=sys.stderr)
            sys.exit(1)
        print("No regression against baseline.", file=sys.stderr)


if __name__ == "__main__":
    main()
