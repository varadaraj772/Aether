import json
import os
import sys
import unittest

BACKEND = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, BACKEND)
sys.path.insert(0, os.path.join(BACKEND, "benchmarks"))

import search_benchmark


class BenchmarkRegressionTests(unittest.TestCase):
    def test_lexical_run_matches_committed_baseline(self):
        with open(os.path.join(BACKEND, "benchmarks", "corpus.json"), encoding="utf-8") as handle:
            result = search_benchmark.run(json.load(handle), "lexical")
        with open(os.path.join(BACKEND, "benchmarks", "baseline-lexical.json"), encoding="utf-8") as handle:
            baseline = json.load(handle)
        self.assertEqual(search_benchmark.compare(result, baseline), [])

    def test_compare_flags_drops_beyond_tolerance_only(self):
        base = {"overall": {"recall@10": 1, "mrr": 1, "ndcg@10": 1}, "categories": {}}
        small = {"overall": {"recall@10": 0.99, "mrr": 1, "ndcg@10": 1}, "categories": {}}
        big = {"overall": {"recall@10": 1, "mrr": 0.8, "ndcg@10": 1}, "categories": {}}
        self.assertEqual(search_benchmark.compare(small, base), [])
        self.assertEqual(len(search_benchmark.compare(big, base)), 1)


if __name__ == "__main__":
    unittest.main()
