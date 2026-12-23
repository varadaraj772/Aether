"""Tests for move/rename identity, overlapping roots, and extraction status."""

import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

BACKEND = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if BACKEND not in sys.path:
    sys.path.insert(0, BACKEND)

import lancedb
import indexer
from watcher import FileChangeHandler


def _model():
    model = mock.Mock()
    model.encode.side_effect = lambda texts, **_: [[0.1] * 768 for _ in texts] if isinstance(texts, list) else [0.1] * 768
    return model


class TempIndex(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name).resolve()
        self.old_db = indexer.db
        indexer.db = lancedb.connect(str(self.root / "db"))
        self.model = _model()
        patcher = mock.patch("index_progress.is_cancelled", return_value=False)
        patcher.start()
        self.addCleanup(patcher.stop)

    def tearDown(self):
        indexer.db = self.old_db
        self.tmp.cleanup()

    def paths(self):
        if indexer.TABLE_NAME not in indexer.db.table_names():
            return []
        rows = indexer.db.open_table(indexer.TABLE_NAME).to_arrow().to_pylist()
        return sorted({row["path"] for row in rows})

    def index(self, name, text="hello world"):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        indexer._index_file(str(path), model=self.model)
        return str(path)


class MoveIdentityTests(TempIndex):
    def test_moved_file_keeps_vectors_without_reembedding(self):
        old = self.index("a.txt", "quarterly budget")
        calls = self.model.encode.call_count
        new = str(self.root / "b.txt")
        os.rename(old, new)
        self.assertTrue(indexer.move_file_in_index(old, new))
        self.assertEqual(self.paths(), [new])
        self.assertEqual(self.model.encode.call_count, calls)

    def test_changed_content_falls_back_to_reindex(self):
        old = self.index("a.txt", "one")
        new = str(self.root / "b.txt")
        os.rename(old, new)
        Path(new).write_text("different", encoding="utf-8")
        self.assertFalse(indexer.move_file_in_index(old, new))

    def test_directory_move_and_delete_remove_stale_rows(self):
        self.index("proj/a.txt")
        self.index("proj/sub/b.txt")
        keep = self.index("other.txt")
        handler = FileChangeHandler()
        event = mock.Mock(is_directory=True, src_path=str(self.root / "proj"), dest_path=str(self.root / "gone"))
        handler.on_moved(event)
        self.assertEqual(self.paths(), [keep])


class OverlappingRootTests(TempIndex):
    def test_deepest_root_owns_file_and_parent_removal_keeps_nested_root(self):
        parent, child = str(self.root / "Docs"), str(self.root / "Docs" / "Work")
        inner = self.index("Docs/Work/x.txt")
        outer = self.index("Docs/y.txt")
        with mock.patch("folders.load_folders", return_value=[parent, child]):
            self.assertEqual(indexer._parent_indexed_folder(inner), child)
            self.assertEqual(indexer._parent_indexed_folder(outer), parent)
            indexer.delete_folder_from_index(parent)
        self.assertEqual(self.paths(), [inner])


class ExtractionStatusTests(TempIndex):
    def test_pdf_ocr_cap_is_reported_as_partial(self):
        reader = mock.Mock(pages=[mock.Mock(extract_text=lambda: "")] * 50)
        with mock.patch.object(indexer, "PdfReader", return_value=reader), mock.patch.object(
            indexer, "ocr_pdf_pages", return_value="scanned words " * 10
        ):
            text, status, note, pages, _ = indexer.extract_pdf_detailed("x.pdf", ocr_max_pages=20)
        self.assertEqual((status, pages), ("partial", 50))
        self.assertIn("20 of 50", note)

    def test_pdf_with_text_layer_is_complete(self):
        reader = mock.Mock(pages=[mock.Mock(extract_text=lambda: "word " * 200)] * 2)
        with mock.patch.object(indexer, "PdfReader", return_value=reader):
            _, status, note, pages, _ = indexer.extract_pdf_detailed("x.pdf")
        self.assertEqual((status, note, pages), ("complete", "", 2))

    def test_status_is_stored_and_surfaced_in_folder_stats(self):
        path = str(self.root / "scan.txt")
        Path(path).write_text("placeholder", encoding="utf-8")
        with mock.patch.object(
            indexer, "extract_text_with_status", return_value=("ocr text", "partial", "OCR covered 1 of 9 pages", 9, None)
        ), mock.patch("folders.get_folder_meta", return_value={}):
            indexer._index_file(path, model=self.model)
            stats = indexer.get_folder_stats(str(self.root))
        row = indexer.db.open_table(indexer.TABLE_NAME).to_arrow().to_pylist()[0]
        self.assertEqual((row["extraction_status"], row["page_count"]), ("partial", 9))
        self.assertEqual(stats["partial_file_count"], 1)
        self.assertIn("1 of 9", stats["partial_samples"][0]["note"])


class PageMappingTests(TempIndex):
    def test_chunks_map_back_to_their_pdf_pages(self):
        page_texts = [(1, "alpha " * 200), (2, "beta " * 200), (3, "gamma " * 200)]
        text, (starts, numbers) = indexer._join_pages(page_texts)
        pairs = indexer.chunk_text_with_offsets(text)
        pages = [indexer._chunk_page(starts, numbers, start) for _, start in pairs]
        self.assertEqual(pages[0], 1)
        self.assertEqual(pages[-1], 3)
        self.assertEqual(pages, sorted(pages))
        self.assertEqual(set(pages), {1, 2, 3})

    def test_ocr_skipped_pages_keep_true_page_numbers(self):
        # Pages 1 and 3 produced text; page 2 was blank. Numbers must stay 1 and 3.
        text, (starts, numbers) = indexer._join_pages([(1, "first"), (3, "third")])
        self.assertEqual(indexer._chunk_page(starts, numbers, text.index("third")), 3)

    def test_chunks_never_span_pages(self):
        # Short pages used to share one chunk and inherit the first page's number.
        text, page_map = indexer._join_pages([(1, "agenda"), (2, "insurance renewal"), (3, "closing")])
        pairs = indexer.chunks_with_pages(text, page_map)
        self.assertEqual(pairs, [("agenda", 1), ("insurance renewal", 2), ("closing", 3)])

    def test_non_pdf_chunks_have_page_zero(self):
        self.assertEqual({page for _, page in indexer.chunks_with_pages("x" * 2000, None)}, {0})

    def test_unknown_page_map_yields_zero(self):
        self.assertEqual(indexer._chunk_page(None, None, 10), 0)

    def test_page_is_stored_on_indexed_rows(self):
        path = str(self.root / "doc.pdf")
        Path(path).write_text("placeholder", encoding="utf-8")
        text, page_map = indexer._join_pages([(1, "alpha " * 200), (2, "beta " * 200)])
        with mock.patch.object(
            indexer, "extract_text_with_status", return_value=(text, "complete", "", 2, page_map)
        ):
            indexer._index_file(path, model=self.model)
        rows = indexer.db.open_table(indexer.TABLE_NAME).to_arrow().to_pylist()
        self.assertEqual(sorted({row["page"] for row in rows}), [1, 2])


class SupportedFormatTests(unittest.TestCase):
    def test_common_text_formats_are_indexed(self):
        for ext in (".rst", ".tex", ".ini", ".rtf" if sys.platform == "darwin" else ".txt"):
            self.assertIn(ext, indexer.SUPPORTED_EXTENSIONS, ext)
        self.assertNotIn(".env", indexer.SUPPORTED_EXTENSIONS)


if __name__ == "__main__":
    unittest.main()
