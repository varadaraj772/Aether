import Foundation
import XCTest
@testable import Aether

final class AetherTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDir(prefix: String = "aether-xctest") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - QuickCalculator

    func testQuickCalculatorValidExpressions() {
        let add = QuickCalculator.evaluate("2 + 3 * 4")
        XCTAssertEqual(add?.formattedValue, "14")

        let parens = QuickCalculator.evaluate("(10 + 5) / 3")
        XCTAssertEqual(parens?.formattedValue, "5")

        let power = QuickCalculator.evaluate("2^10")
        XCTAssertEqual(power?.formattedValue, "1024")

        let temp = QuickCalculator.evaluate("100 c to f")
        XCTAssertEqual(temp?.formattedValue, "212 °F")

        let storage = QuickCalculator.evaluate("1024 mb to gb")
        XCTAssertEqual(storage?.formattedValue, "1 GB")
    }

    func testQuickCalculatorRejectsInvalidAndUnsafeInputs() {
        XCTAssertNil(QuickCalculator.evaluate(""))
        XCTAssertNil(QuickCalculator.evaluate("   "))
        XCTAssertNil(QuickCalculator.evaluate("hello world"))
        XCTAssertNil(QuickCalculator.evaluate("1 / 0"))
        XCTAssertNil(QuickCalculator.evaluate(String(repeating: "1+", count: 70) + "1"))
    }

    // MARK: - ClipboardHistoryStore

    func testClipboardHistoryStoreRecordSearchAndLimits() throws {
        let tmpDir = try makeTempDir(prefix: "aether-clip")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        setenv("AETHER_DIR", tmpDir.path, 1)
        let store = ClipboardHistoryStore()

        store.record("swift concurrency actor isolation")
        store.record("quarterly budget spreadsheet")
        store.record("   \n  ") // whitespace-only ignored
        store.record(String(repeating: "x", count: 100_001)) // > 100 KB ignored

        let all = store.search("", limit: 10)
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.first?.content, "quarterly budget spreadsheet")

        let filtered = store.search("concurrency", limit: 10)
        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered.first?.content, "swift concurrency actor isolation")
    }

    // MARK: - AppLauncherService

    func testAppLauncherServiceEmptyQueryReturnsEmpty() {
        XCTAssertTrue(AppLauncherService.shared.matching("").isEmpty)
        XCTAssertTrue(AppLauncherService.shared.matching("   \n").isEmpty)
    }

    // MARK: - NativeExtractor

    func testNativeExtractorTextAndEdgeCases() throws {
        let tmpDir = try makeTempDir(prefix: "aether-extract")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Plain text
        let txtURL = tmpDir.appendingPathComponent("notes.md")
        try "# Project Alpha\nNeural search notes.".write(to: txtURL, atomically: true, encoding: .utf8)
        let txtDoc = NativeExtractor.extract(url: txtURL)
        XCTAssertNotNil(txtDoc)
        XCTAssertTrue(txtDoc?.text.contains("Neural search notes.") == true)

        // 2. Empty file -> nil
        let emptyURL = tmpDir.appendingPathComponent("empty.txt")
        try Data().write(to: emptyURL)
        XCTAssertNil(NativeExtractor.extract(url: emptyURL))

        // 3. Binary NUL bytes disguised as .txt -> nil
        let nulURL = tmpDir.appendingPathComponent("binary.txt")
        try Data([0x48, 0x65, 0x00, 0x6C, 0x6F]).write(to: nulURL)
        XCTAssertNil(NativeExtractor.extract(url: nulURL))

        // 4. Oversized file (> 12 MB) -> nil
        let bigURL = tmpDir.appendingPathComponent("huge.txt")
        try Data(repeating: 0x41, count: 13 * 1024 * 1024).write(to: bigURL)
        XCTAssertNil(NativeExtractor.extract(url: bigURL))

        // 5. Corrupt PDF / DOCX / XLSX / PPTX -> nil without crashing
        for ext in ["pdf", "docx", "xlsx", "pptx"] {
            let corruptURL = tmpDir.appendingPathComponent("corrupt.\(ext)")
            try Data("not a valid \(ext)".utf8).write(to: corruptURL)
            XCTAssertNil(NativeExtractor.extract(url: corruptURL), "Corrupt .\(ext) should return nil cleanly")
        }

        // 6. Valid RTF
        let rtfURL = tmpDir.appendingPathComponent("memo.rtf")
        let rtf = #"{\rtf1\ansi{\fonttbl\f0 Helvetica;}\f0\pard Hello RTF World\par}"#
        try rtf.write(to: rtfURL, atomically: true, encoding: .utf8)
        let rtfDoc = NativeExtractor.extract(url: rtfURL)
        XCTAssertNotNil(rtfDoc)
        XCTAssertTrue(rtfDoc?.text.contains("Hello RTF World") == true)

        // 7. Valid EML
        let emlURL = tmpDir.appendingPathComponent("message.eml")
        let eml = """
        From: alice@example.com
        Subject: Quarterly Launch Plan

        Please review the attached roadmap.
        """
        try eml.write(to: emlURL, atomically: true, encoding: .utf8)
        let emlDoc = NativeExtractor.extract(url: emlURL)
        XCTAssertNotNil(emlDoc)
        XCTAssertTrue(emlDoc?.text.contains("Quarterly Launch Plan") == true)
        XCTAssertTrue(emlDoc?.text.contains("attached roadmap") == true)
    }

    func testNativeExtractorChunkText() {
        XCTAssertTrue(NativeExtractor.chunkText("").isEmpty)

        let short = "Short paragraph."
        XCTAssertEqual(NativeExtractor.chunkText(short), [short])

        let long = String(repeating: "quantum neural search index ", count: 120)
        let chunks = NativeExtractor.chunkText(long)
        XCTAssertGreaterThan(chunks.count, 1)
    }

    // MARK: - NativeIndexStore

    func testNativeIndexStoreCRUDWildcardSafetyAndWAL() throws {
        let tmpDir = try makeTempDir(prefix: "aether-store")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = NativeIndexStore(baseDir: tmpDir)
        let folderA = "/tmp/folder_100%_test"
        let folderB = "/tmp/folderX100Ytest"
        let fileA = "\(folderA)/doc.md"
        let fileB = "\(folderB)/doc.md"

        store.replaceDocument(path: fileA, records: [
            StoredChunkRecord(
                path: fileA,
                fileName: "doc.md",
                folder: folderA,
                chunkId: 0,
                content: "quantum lattice cryptography specification",
                fileKind: "md",
                sha256: "sha_a",
                sizeBytes: 42,
                modifiedAt: 1_700_000_000,
                vector: nil
            )
        ])
        store.replaceDocument(path: fileB, records: [
            StoredChunkRecord(
                path: fileB,
                fileName: "doc.md",
                folder: folderB,
                chunkId: 0,
                content: "unrelated bakery recipe",
                fileKind: "md",
                sha256: "sha_b",
                sizeBytes: 24,
                modifiedAt: 1_700_000_000,
                vector: nil
            )
        ])

        let statsA = store.folderStats(for: folderA)
        XCTAssertTrue(statsA.indexed)
        XCTAssertEqual(statsA.fileCount, 1)
        XCTAssertEqual(statsA.chunkCount, 1)

        // Wildcard % and _ in folderA must not match folderB
        let pathsA = store.indexedPaths(in: folderA)
        XCTAssertEqual(pathsA, [fileA])

        let hits = store.searchLexical(query: "cryptography", folder: folderA, limit: 10)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.path, fileA)

        // Update existing path replaces previous chunks cleanly
        store.replaceDocument(path: fileA, records: [
            StoredChunkRecord(
                path: fileA,
                fileName: "doc.md",
                folder: folderA,
                chunkId: 0,
                content: "post quantum lattice signature",
                fileKind: "md",
                sha256: "sha_a2",
                sizeBytes: 30,
                modifiedAt: 1_700_000_100,
                vector: nil
            )
        ])
        XCTAssertEqual(store.folderStats(for: folderA).chunkCount, 1)
        XCTAssertEqual(store.fileSignature(for: fileA)?.sha256, "sha_a2")

        // Delete path removes from store
        store.deletePath(fileA)
        XCTAssertEqual(store.folderStats(for: folderA).fileCount, 0)
        XCTAssertTrue(store.searchLexical(query: "signature", folder: folderA).isEmpty)

        // Delete folderB cleans up remaining folder
        store.deleteFolder(folderB)
        XCTAssertEqual(store.folderStats(for: folderB).fileCount, 0)

        store.checkpointWAL()
    }

    // MARK: - NativeBackend End-to-End & Search Operators

    func testNativeBackendIndexAndSearchOperators() async throws {
        let aetherDir = try makeTempDir(prefix: "aether-backend-state")
        let docsDir = try makeTempDir(prefix: "aether-backend-docs")
        let subDir = docsDir.appendingPathComponent("research", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: aetherDir)
            try? FileManager.default.removeItem(at: docsDir)
        }

        let mdFile = subDir.appendingPathComponent("roadmap.md")
        try "Aether neural architecture milestone one".write(to: mdFile, atomically: true, encoding: .utf8)

        let pyFile = docsDir.appendingPathComponent("engine.py")
        try "def compute_neural_score():\n    return 42\n".write(to: pyFile, atomically: true, encoding: .utf8)

        setenv("AETHER_DIR", aetherDir.path, 1)
        let backend = NativeBackend()

        let ping: [String: Bool] = try await backend.request("ping")
        XCTAssertEqual(ping["ok"], true)

        try await backend.requestVoid("save_folder", args: ["folder": docsDir.path])
        try await backend.requestVoid("index_folder", args: ["folder": docsDir.path, "force": true])

        // Poll index_status until done
        struct TestIndexStatus: Decodable {
            let active: Bool
            let done: Bool
            let error: String?
        }
        var finished = false
        for _ in 0..<40 {
            let status: TestIndexStatus = try await backend.request("index_status")
            if status.done && !status.active {
                finished = true
                XCTAssertNil(status.error)
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(finished, "Indexing should complete within 2 seconds")

        // Plain search
        let plain: [SearchResultItem] = try await backend.request("search", args: [
            "query": "neural",
            "folder": docsDir.path,
            "limit": 10
        ])
        XCTAssertEqual(plain.count, 2)

        // kind: operator
        let onlyPy: [SearchResultItem] = try await backend.request("search", args: [
            "query": "kind:py neural",
            "folder": docsDir.path,
            "limit": 10
        ])
        XCTAssertEqual(onlyPy.count, 1)
        XCTAssertEqual(onlyPy.first?.fileName, "engine.py")

        // in: operator
        let onlySub: [SearchResultItem] = try await backend.request("search", args: [
            "query": "in:research neural",
            "folder": docsDir.path,
            "limit": 10
        ])
        XCTAssertEqual(onlySub.count, 1)
        XCTAssertEqual(onlySub.first?.fileName, "roadmap.md")

        // Exact phrase operator
        let exact: [SearchResultItem] = try await backend.request("search", args: [
            "query": "\"milestone one\"",
            "folder": docsDir.path,
            "limit": 10
        ])
        XCTAssertEqual(exact.count, 1)
        XCTAssertEqual(exact.first?.fileName, "roadmap.md")

        // Future after: date returns 0 results
        let future: [SearchResultItem] = try await backend.request("search", args: [
            "query": "after:2099-01-01 neural",
            "folder": docsDir.path,
            "limit": 10
        ])
        XCTAssertTrue(future.isEmpty)

        // Cleanup via delete_folder
        try await backend.requestVoid("delete_folder", args: ["folder": docsDir.path])
        let stats: FolderStats = try await backend.request("folder_stats", args: ["folder": docsDir.path])
        XCTAssertFalse(stats.indexed)
        XCTAssertEqual(stats.fileCount, 0)
    }

    // MARK: - LauncherPanel & BackendRouter

    @MainActor
    func testLauncherPanelWindowTraitsAndCancelCallback() {
        let panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500))
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.styleMask.contains(.titled))
        XCTAssertTrue(panel.collectionBehavior.contains(.transient))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))

        var cancelled = false
        panel.onCancel = { cancelled = true }
        panel.cancelOperation(nil)
        XCTAssertTrue(cancelled)
    }

    func testBackendRouterNativePing() async throws {
        await BackendRouter.shared.setUseMultimodal(false)
        let useMultimodal = await BackendRouter.shared.useMultimodal
        XCTAssertFalse(useMultimodal)
        let ping: [String: Bool] = try await BackendRouter.shared.request("ping")
        XCTAssertEqual(ping["ok"], true)
    }

    // MARK: - FolderStats (extraction warnings / migration)

    func testFolderStatsDecodesLegacyPayloadWithDefaults() throws {
        let json = #"{"indexed": true, "file_count": 3, "chunk_count": 9}"#.data(using: .utf8)!
        let stats = try JSONDecoder().decode(FolderStats.self, from: json)
        XCTAssertFalse(stats.needsReindex)
        XCTAssertEqual(stats.partialFileCount, 0)
        XCTAssertTrue(stats.partialSamples.isEmpty)
        XCTAssertEqual(stats.statusText, "3 files")
    }

    func testFolderStatsSurfacesReindexAndPartialExtraction() throws {
        let partial = #"""
        {"indexed": true, "file_count": 10, "chunk_count": 40, "partial_file_count": 2,
         "ocr_file_count": 1,
         "partial_samples": [{"path": "/a/scan.pdf", "note": "OCR covered the first 20 of 50 pages"}]}
        """#.data(using: .utf8)!
        let stats = try JSONDecoder().decode(FolderStats.self, from: partial)
        XCTAssertEqual(stats.statusText, "10 files · 2 files partly searchable")
        XCTAssertEqual(stats.partialSamples.first?.path, "/a/scan.pdf")

        let stale = #"{"indexed": true, "file_count": 5, "chunk_count": 5, "needs_reindex": true}"#.data(using: .utf8)!
        XCTAssertEqual(
            try JSONDecoder().decode(FolderStats.self, from: stale).statusText,
            "Needs re-index (search model changed)"
        )
    }

    func testFolderStatsUnindexedStatus() {
        XCTAssertEqual(FolderStats(indexed: false, fileCount: 0, chunkCount: 0).statusText, "Not indexed")
        XCTAssertEqual(
            FolderStats(indexed: true, fileCount: 1, chunkCount: 1, partialFileCount: 1).statusText,
            "1 files · 1 file partly searchable"
        )
    }

    // MARK: - ExcludePathStore

    func testExcludePathNormalizationDeduplicatesAndTrims() {
        let result = ExcludePathStore.normalize([" node_modules ", "node_modules", "", "build"])
        XCTAssertEqual(result.filter { $0 == "node_modules" }.count, 1)
        XCTAssertFalse(result.contains(""))
        XCTAssertTrue(result.contains("build"))
    }

    // MARK: - BackendClient protocol edge cases (fake bridge process)

    private static let fakeBridge = #"""
    import json, os, sys, time
    out = sys.stdout.buffer
    for raw in sys.stdin:
        req = json.loads(raw)
        rid, cmd, args = req["id"], req["cmd"], req.get("args", {})
        def reply(obj):
            return (json.dumps(obj, ensure_ascii=False) + "\n").encode("utf-8")
        if cmd == "echo":
            out.write(reply({"id": rid, "ok": True, "data": args})); out.flush()
        elif cmd == "split_utf8":
            data = reply({"id": rid, "ok": True, "data": {"text": "caf\u00e9 \u65e5\u672c\u8a9e"}})
            cut = data.index("\u00e9".encode("utf-8")) + 1  # mid-character
            out.write(data[:cut]); out.flush(); time.sleep(0.15)
            out.write(data[cut:]); out.flush()
        elif cmd == "split_line":
            data = reply({"id": rid, "ok": True, "data": {"n": 7}})
            out.write(data[:5]); out.flush(); time.sleep(0.15)
            out.write(data[5:]); out.flush()
        elif cmd == "garbage":
            out.write(b"this is not json\n"); out.write(b'{"id": 999, "ok": true}\n')
            out.write(reply({"id": rid, "ok": True, "data": {"after": "garbage"}})); out.flush()
        elif cmd == "fail":
            out.write(reply({"id": rid, "ok": False, "error": "nope"})); out.flush()
        elif cmd == "crash":
            sys.stderr.write("boom happened"); sys.stderr.flush(); os._exit(3)
        elif cmd == "hang":
            pass
    """#

    private func makeFakeClient(timeout: Duration? = nil) throws -> (BackendClient, URL) {
        let dir = try makeTempDir(prefix: "aether-fakebridge")
        let script = dir.appendingPathComponent("bridge.py")
        try Self.fakeBridge.write(to: script, atomically: true, encoding: .utf8)
        let paths = BackendLocator.BackendPaths(python: "/usr/bin/python3", bridge: script.path)
        return (BackendClient(paths: paths, timeoutOverride: timeout), dir)
    }

    private struct Echo: Codable, Equatable { let msg: String }
    private struct Text: Codable { let text: String }
    private struct Count: Codable { let n: Int }
    private struct After: Codable { let after: String }

    func testBackendClientRoundTrip() async throws {
        let (client, dir) = try makeFakeClient(timeout: .seconds(10))
        defer { try? FileManager.default.removeItem(at: dir) }
        let reply: Echo = try await client.request("echo", args: ["msg": "hello"])
        XCTAssertEqual(reply, Echo(msg: "hello"))
        await client.stop()
    }

    func testBackendClientReassemblesResponseSplitMidCharacter() async throws {
        let (client, dir) = try makeFakeClient(timeout: .seconds(10))
        defer { try? FileManager.default.removeItem(at: dir) }
        let reply: Text = try await client.request("split_utf8")
        XCTAssertEqual(reply.text, "café 日本語")
        await client.stop()
    }

    func testBackendClientReassemblesPartialLine() async throws {
        let (client, dir) = try makeFakeClient(timeout: .seconds(10))
        defer { try? FileManager.default.removeItem(at: dir) }
        let reply: Count = try await client.request("split_line")
        XCTAssertEqual(reply.n, 7)
        await client.stop()
    }

    func testBackendClientIgnoresMalformedAndUnknownIDLines() async throws {
        let (client, dir) = try makeFakeClient(timeout: .seconds(10))
        defer { try? FileManager.default.removeItem(at: dir) }
        let reply: After = try await client.request("garbage")
        XCTAssertEqual(reply.after, "garbage")
        await client.stop()
    }

    func testBackendClientSurfacesServerError() async throws {
        let (client, dir) = try makeFakeClient(timeout: .seconds(10))
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try await client.requestVoid("fail")
            XCTFail("expected error")
        } catch BackendError.serverError(let message) {
            XCTAssertEqual(message, "nope")
        }
        await client.stop()
    }

    func testBackendClientCrashFailsPendingRequestWithStderrTail() async throws {
        let (client, dir) = try makeFakeClient(timeout: .seconds(10))
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try await client.requestVoid("crash")
            XCTFail("expected error")
        } catch BackendError.serverError(let message) {
            XCTAssertTrue(message.contains("exited unexpectedly"), message)
            XCTAssertTrue(message.contains("boom happened"), message)
        }
        // A fresh request restarts the process and works again.
        let reply: Echo = try await client.request("echo", args: ["msg": "again"])
        XCTAssertEqual(reply.msg, "again")
        await client.stop()
    }

    func testBackendClientTimeoutDoesNotPoisonLaterRequests() async throws {
        let (client, dir) = try makeFakeClient(timeout: .milliseconds(400))
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try await client.requestVoid("hang")
            XCTFail("expected timeout")
        } catch BackendError.timedOut {
            // expected
        }
        let reply: Echo = try await client.request("echo", args: ["msg": "ok"])
        XCTAssertEqual(reply.msg, "ok")
        await client.stop()
    }

    func testBackendClientUnavailableWhenExecutableMissing() async {
        let paths = BackendLocator.BackendPaths(python: "/nonexistent/python", bridge: "/nonexistent/bridge.py")
        let client = BackendClient(paths: paths, timeoutOverride: .seconds(2))
        do {
            try await client.requestVoid("echo")
            XCTFail("expected error")
        } catch {
            // Process launch failure must surface as an error, not hang.
        }
    }

    func testSearchResultDecodesPageAndTreatsZeroAsUnknown() throws {
        let withPage = #"{"path": "/a.pdf", "file_name": "a.pdf", "chunk_id": 2, "page": 12}"#.data(using: .utf8)!
        let item = try JSONDecoder().decode(SearchResultItem.self, from: withPage)
        XCTAssertEqual(item.page, 12)
        XCTAssertEqual(item.pageLabel, "p. 12")

        let unknown = #"{"path": "/a.pdf", "file_name": "a.pdf", "page": 0}"#.data(using: .utf8)!
        XCTAssertNil(try JSONDecoder().decode(SearchResultItem.self, from: unknown).page)
        let missing = #"{"path": "/a.txt", "file_name": "a.txt"}"#.data(using: .utf8)!
        XCTAssertNil(try JSONDecoder().decode(SearchResultItem.self, from: missing).pageLabel)
    }
}
