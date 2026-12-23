import Foundation
import SQLite3

struct StoredChunkRecord {
    let path: String
    let fileName: String
    let folder: String
    let chunkId: Int
    let content: String
    let fileKind: String
    let sha256: String
    let sizeBytes: Int64
    let modifiedAt: TimeInterval
    let vector: [Float]?
    var page: Int = 0
}

struct LexicalCandidate {
    let path: String
    let fileName: String
    let folder: String
    let chunkId: Int
    let content: String
    let modifiedAt: TimeInterval
    let bm25Score: Double
    var page: Int = 0
}

struct SemanticCandidate {
    let path: String
    let fileName: String
    let folder: String
    let chunkId: Int
    let content: String
    let modifiedAt: TimeInterval
    let similarity: Double
    var page: Int = 0
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class NativeIndexStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.aether.sqlite", qos: .userInitiated)
    let dbURL: URL

    init(baseDir: URL) {
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.dbURL = baseDir.appendingPathComponent("aether_index.sqlite")
        queue.sync {
            openAndMigrate()
        }
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func openAndMigrate() {
        guard sqlite3_open_v2(
            dbURL.path,
            &db,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
            nil
        ) == SQLITE_OK else {
            return
        }

        exec("PRAGMA journal_mode=WAL;")
        exec("PRAGMA synchronous=NORMAL;")
        exec("PRAGMA temp_store=MEMORY;")

        exec("""
        CREATE TABLE IF NOT EXISTS chunks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            path TEXT NOT NULL,
            file_name TEXT NOT NULL,
            folder TEXT NOT NULL,
            chunk_id INTEGER NOT NULL,
            content TEXT NOT NULL,
            file_kind TEXT NOT NULL,
            sha256 TEXT NOT NULL,
            size_bytes INTEGER NOT NULL,
            modified_at REAL NOT NULL,
            vector BLOB
        );
        """)
        migratePageColumn()
        exec("CREATE INDEX IF NOT EXISTS idx_chunks_path ON chunks(path);")
        exec("CREATE INDEX IF NOT EXISTS idx_chunks_folder ON chunks(folder);")
        exec("CREATE INDEX IF NOT EXISTS idx_chunks_sha ON chunks(sha256);")

        exec("""
        CREATE VIRTUAL TABLE IF NOT EXISTS chunks_fts USING fts5(
            file_name,
            content,
            path UNINDEXED,
            chunk_id UNINDEXED,
            tokenize='porter unicode61'
        );
        """)
    }

    /// Older indexes have no per-chunk page; add the column (0 = unknown).
    private func migratePageColumn() {
        guard let db else { return }
        var stmt: OpaquePointer?
        var hasPage = false
        if sqlite3_prepare_v2(db, "PRAGMA table_info(chunks);", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let name = sqlite3_column_text(stmt, 1), String(cString: name) == "page" { hasPage = true }
            }
        }
        sqlite3_finalize(stmt)
        if !hasPage { exec("ALTER TABLE chunks ADD COLUMN page INTEGER NOT NULL DEFAULT 0;") }
    }

    /// True when a PDF was indexed before page tracking existed, so it should be re-extracted.
    func needsPageBackfill(path: String) -> Bool {
        queue.sync {
            guard let db else { return false }
            let sql = "SELECT 1 FROM chunks WHERE path = ? AND file_kind = 'pdf' GROUP BY path HAVING MAX(page) = 0 LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, path, -1, SQLITE_TRANSIENT)
            return sqlite3_step(stmt) == SQLITE_ROW
        }
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    func fileSignature(for path: String) -> (sha256: String, modifiedAt: TimeInterval)? {
        queue.sync {
            guard let db else { return nil }
            let sql = "SELECT sha256, modified_at FROM chunks WHERE path = ? LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, path, -1, SQLITE_TRANSIENT)
            if sqlite3_step(stmt) == SQLITE_ROW {
                let sha = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                let mtime = sqlite3_column_double(stmt, 1)
                return (sha, mtime)
            }
            return nil
        }
    }

    func replaceDocument(path: String, records: [StoredChunkRecord]) {
        queue.sync {
            guard let db else { return }
            exec("BEGIN IMMEDIATE TRANSACTION;")
            deletePathLocked(path)

            let insertChunk = """
            INSERT INTO chunks (path, file_name, folder, chunk_id, content, file_kind, sha256, size_bytes, modified_at, vector, page)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            let insertFTS = """
            INSERT INTO chunks_fts (rowid, file_name, content, path, chunk_id)
            VALUES (?, ?, ?, ?, ?);
            """

            var chunkStmt: OpaquePointer?
            var ftsStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, insertChunk, -1, &chunkStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, insertFTS, -1, &ftsStmt, nil) == SQLITE_OK
            else {
                sqlite3_finalize(chunkStmt)
                sqlite3_finalize(ftsStmt)
                exec("ROLLBACK;")
                return
            }
            defer {
                sqlite3_finalize(chunkStmt)
                sqlite3_finalize(ftsStmt)
            }

            for rec in records {
                sqlite3_reset(chunkStmt)
                sqlite3_bind_text(chunkStmt, 1, rec.path, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(chunkStmt, 2, rec.fileName, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(chunkStmt, 3, rec.folder, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int(chunkStmt, 4, Int32(rec.chunkId))
                sqlite3_bind_text(chunkStmt, 5, rec.content, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(chunkStmt, 6, rec.fileKind, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(chunkStmt, 7, rec.sha256, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int64(chunkStmt, 8, rec.sizeBytes)
                sqlite3_bind_double(chunkStmt, 9, rec.modifiedAt)
                if let vec = rec.vector {
                    let data = vec.withUnsafeBufferPointer { Data(buffer: $0) }
                    _ = data.withUnsafeBytes { ptr in
                        sqlite3_bind_blob(chunkStmt, 10, ptr.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
                    }
                } else {
                    sqlite3_bind_null(chunkStmt, 10)
                }
                sqlite3_bind_int(chunkStmt, 11, Int32(rec.page))

                if sqlite3_step(chunkStmt) == SQLITE_DONE {
                    let rowId = sqlite3_last_insert_rowid(db)
                    sqlite3_reset(ftsStmt)
                    sqlite3_bind_int64(ftsStmt, 1, rowId)
                    sqlite3_bind_text(ftsStmt, 2, rec.fileName, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(ftsStmt, 3, rec.content, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(ftsStmt, 4, rec.path, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_int(ftsStmt, 5, Int32(rec.chunkId))
                    sqlite3_step(ftsStmt)
                }
            }

            exec("COMMIT;")
        }
    }

    func deletePath(_ path: String) {
        queue.sync {
            exec("BEGIN IMMEDIATE TRANSACTION;")
            deletePathLocked(path)
            exec("COMMIT;")
        }
    }

    func deleteFolder(_ folder: String) {
        let normalized = (folder as NSString).standardizingPath
        let prefix = normalized.hasSuffix("/") ? normalized : normalized + "/"
        queue.sync {
            guard let db else { return }
            exec("BEGIN IMMEDIATE TRANSACTION;")
            let sqlFTS = "DELETE FROM chunks_fts WHERE path = ? OR substr(path, 1, length(?)) = ?;"
            var stmtFTS: OpaquePointer?
            if sqlite3_prepare_v2(db, sqlFTS, -1, &stmtFTS, nil) == SQLITE_OK {
                sqlite3_bind_text(stmtFTS, 1, normalized, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmtFTS, 2, prefix, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmtFTS, 3, prefix, -1, SQLITE_TRANSIENT)
                sqlite3_step(stmtFTS)
            }
            sqlite3_finalize(stmtFTS)

            let sqlChunks = "DELETE FROM chunks WHERE path = ? OR substr(path, 1, length(?)) = ?;"
            var stmtChunks: OpaquePointer?
            if sqlite3_prepare_v2(db, sqlChunks, -1, &stmtChunks, nil) == SQLITE_OK {
                sqlite3_bind_text(stmtChunks, 1, normalized, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmtChunks, 2, prefix, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmtChunks, 3, prefix, -1, SQLITE_TRANSIENT)
                sqlite3_step(stmtChunks)
            }
            sqlite3_finalize(stmtChunks)
            exec("COMMIT;")
            exec("PRAGMA wal_checkpoint(TRUNCATE);")
        }
    }

    func checkpointWAL() {
        queue.async { [weak self] in
            self?.exec("PRAGMA wal_checkpoint(PASSIVE);")
        }
    }

    private func deletePathLocked(_ path: String) {
        guard let db else { return }
        let sqlFTS = "DELETE FROM chunks_fts WHERE path = ?;"
        var stmtFTS: OpaquePointer?
        if sqlite3_prepare_v2(db, sqlFTS, -1, &stmtFTS, nil) == SQLITE_OK {
            sqlite3_bind_text(stmtFTS, 1, path, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmtFTS)
        }
        sqlite3_finalize(stmtFTS)

        let sqlChunks = "DELETE FROM chunks WHERE path = ?;"
        var stmtChunks: OpaquePointer?
        if sqlite3_prepare_v2(db, sqlChunks, -1, &stmtChunks, nil) == SQLITE_OK {
            sqlite3_bind_text(stmtChunks, 1, path, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmtChunks)
        }
        sqlite3_finalize(stmtChunks)
    }

    func indexedPaths(in folder: String) -> Set<String> {
        let normalized = (folder as NSString).standardizingPath
        let prefix = normalized.hasSuffix("/") ? normalized : normalized + "/"
        return queue.sync {
            guard let db else { return [] }
            let sql = "SELECT DISTINCT path FROM chunks WHERE path = ? OR substr(path, 1, length(?)) = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, normalized, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, prefix, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, prefix, -1, SQLITE_TRANSIENT)
            var result: Set<String> = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let ptr = sqlite3_column_text(stmt, 0) {
                    result.insert(String(cString: ptr))
                }
            }
            return result
        }
    }

    func folderStats(for folder: String) -> FolderStats {
        let normalized = (folder as NSString).standardizingPath
        let prefix = normalized.hasSuffix("/") ? normalized : normalized + "/"
        return queue.sync {
            guard let db else { return FolderStats(indexed: false, fileCount: 0, chunkCount: 0) }
            let sql = """
            SELECT COUNT(DISTINCT path), COUNT(*), MAX(modified_at)
            FROM chunks
            WHERE path = ? OR substr(path, 1, length(?)) = ?;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                return FolderStats(indexed: false, fileCount: 0, chunkCount: 0)
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, normalized, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, prefix, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, prefix, -1, SQLITE_TRANSIENT)
            if sqlite3_step(stmt) == SQLITE_ROW {
                let files = Int(sqlite3_column_int(stmt, 0))
                let chunks = Int(sqlite3_column_int(stmt, 1))
                return FolderStats(indexed: files > 0, fileCount: files, chunkCount: chunks)
            }
            return FolderStats(indexed: false, fileCount: 0, chunkCount: 0)
        }
    }

    func searchLexical(query: String, folder: String?, limit: Int = 60, requireAll: Bool = false) -> [LexicalCandidate] {
        let ftsQuery = buildFTSQuery(query, requireAll: requireAll)
        guard !ftsQuery.isEmpty else { return [] }

        return queue.sync {
            guard let db else { return [] }
            var sql = """
            SELECT c.path, c.file_name, c.folder, c.chunk_id, c.content, c.modified_at, bm25(chunks_fts) AS rank, c.page
            FROM chunks_fts
            JOIN chunks c ON c.id = chunks_fts.rowid
            WHERE chunks_fts MATCH ?
            """
            if folder != nil {
                sql += " AND (c.path = ? OR substr(c.path, 1, length(?)) = ?)"
            }
            sql += " ORDER BY rank LIMIT ?;"

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }

            var idx: Int32 = 1
            sqlite3_bind_text(stmt, idx, ftsQuery, -1, SQLITE_TRANSIENT); idx += 1
            if let folder {
                let norm = (folder as NSString).standardizingPath
                let prefix = norm.hasSuffix("/") ? norm : norm + "/"
                sqlite3_bind_text(stmt, idx, norm, -1, SQLITE_TRANSIENT); idx += 1
                sqlite3_bind_text(stmt, idx, prefix, -1, SQLITE_TRANSIENT); idx += 1
                sqlite3_bind_text(stmt, idx, prefix, -1, SQLITE_TRANSIENT); idx += 1
            }
            sqlite3_bind_int(stmt, idx, Int32(limit))

            var results: [LexicalCandidate] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let path = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                let fileName = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let fol = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                let chunkId = Int(sqlite3_column_int(stmt, 3))
                let content = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
                let mtime = sqlite3_column_double(stmt, 5)
                let bm25 = sqlite3_column_double(stmt, 6)
                results.append(LexicalCandidate(
                    path: path, fileName: fileName, folder: fol,
                    chunkId: chunkId, content: content, modifiedAt: mtime,
                    bm25Score: -bm25,
                    page: Int(sqlite3_column_int(stmt, 7))
                ))
            }
            return results
        }
    }

    /// Substring search for scripts without word spaces (CJK). FTS5's unicode61 tokenizer
    /// keeps a whole run of such characters as one token, so word queries miss mid-run text.
    func searchSubstring(query: String, folder: String?, limit: Int = 40) -> [LexicalCandidate] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 2 else { return [] }
        let escaped = needle
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return queue.sync {
            guard let db else { return [] }
            var sql = "SELECT path, file_name, folder, chunk_id, content, modified_at, page FROM chunks WHERE content LIKE ? ESCAPE '\\'"
            if folder != nil { sql += " AND (path = ? OR substr(path, 1, length(?)) = ?)" }
            sql += " LIMIT ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var idx: Int32 = 1
            sqlite3_bind_text(stmt, idx, "%\(escaped)%", -1, SQLITE_TRANSIENT); idx += 1
            if let folder {
                let norm = (folder as NSString).standardizingPath
                let prefix = norm.hasSuffix("/") ? norm : norm + "/"
                sqlite3_bind_text(stmt, idx, norm, -1, SQLITE_TRANSIENT); idx += 1
                sqlite3_bind_text(stmt, idx, prefix, -1, SQLITE_TRANSIENT); idx += 1
                sqlite3_bind_text(stmt, idx, prefix, -1, SQLITE_TRANSIENT); idx += 1
            }
            sqlite3_bind_int(stmt, idx, Int32(limit))
            var results: [LexicalCandidate] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                func col(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
                results.append(LexicalCandidate(
                    path: col(0), fileName: col(1), folder: col(2),
                    chunkId: Int(sqlite3_column_int(stmt, 3)), content: col(4),
                    modifiedAt: sqlite3_column_double(stmt, 5), bm25Score: 1.0,
                    page: Int(sqlite3_column_int(stmt, 6))
                ))
            }
            return results
        }
    }

    func searchSemantic(queryVector: [Float], folder: String?, limit: Int = 60) -> [SemanticCandidate] {
        queue.sync {
            guard let db else { return [] }
            var sql = "SELECT id, vector FROM chunks WHERE vector IS NOT NULL"
            if folder != nil {
                sql += " AND (path = ? OR substr(path, 1, length(?)) = ?)"
            }

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }

            if let folder {
                let norm = (folder as NSString).standardizingPath
                let prefix = norm.hasSuffix("/") ? norm : norm + "/"
                sqlite3_bind_text(stmt, 1, norm, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 2, prefix, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 3, prefix, -1, SQLITE_TRANSIENT)
            }

            var topHits: [(id: Int64, similarity: Double)] = []
            var scratch = [Float](repeating: 0, count: queryVector.count)
            let expectedBytes = queryVector.count * MemoryLayout<Float>.size

            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let blob = sqlite3_column_blob(stmt, 1) else { continue }
                let byteCount = Int(sqlite3_column_bytes(stmt, 1))
                guard byteCount == expectedBytes else { continue }
                _ = scratch.withUnsafeMutableBytes { dst in
                    memcpy(dst.baseAddress, blob, expectedBytes)
                }
                let sim = Double(NativeEmbedder.cosineSimilarity(queryVector, scratch))
                guard sim > 0.05 else { continue }
                let rowID = sqlite3_column_int64(stmt, 0)
                topHits.append((rowID, sim))
            }

            topHits.sort { $0.similarity > $1.similarity }
            if topHits.count > limit {
                topHits.removeLast(topHits.count - limit)
            }
            guard !topHits.isEmpty else { return [] }

            let fetchSQL = "SELECT path, file_name, folder, chunk_id, content, modified_at, page FROM chunks WHERE id = ?;"
            var fetchStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, fetchSQL, -1, &fetchStmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(fetchStmt) }

            var results: [SemanticCandidate] = []
            results.reserveCapacity(topHits.count)
            for hit in topHits {
                sqlite3_reset(fetchStmt)
                sqlite3_bind_int64(fetchStmt, 1, hit.id)
                if sqlite3_step(fetchStmt) == SQLITE_ROW {
                    let path = sqlite3_column_text(fetchStmt, 0).map { String(cString: $0) } ?? ""
                    let fileName = sqlite3_column_text(fetchStmt, 1).map { String(cString: $0) } ?? ""
                    let fol = sqlite3_column_text(fetchStmt, 2).map { String(cString: $0) } ?? ""
                    let chunkId = Int(sqlite3_column_int(fetchStmt, 3))
                    let content = sqlite3_column_text(fetchStmt, 4).map { String(cString: $0) } ?? ""
                    let mtime = sqlite3_column_double(fetchStmt, 5)
                    results.append(SemanticCandidate(
                        path: path, fileName: fileName, folder: fol,
                        chunkId: chunkId, content: content, modifiedAt: mtime,
                        similarity: hit.similarity,
                        page: Int(sqlite3_column_int(fetchStmt, 6))
                    ))
                }
            }
            return results
        }
    }

    func vectorForPath(_ path: String) -> [Float]? {
        queue.sync {
            guard let db else { return nil }
            let sql = "SELECT vector FROM chunks WHERE path = ? AND vector IS NOT NULL LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, path, -1, SQLITE_TRANSIENT)
            if sqlite3_step(stmt) == SQLITE_ROW, let blob = sqlite3_column_blob(stmt, 0) {
                let count = Int(sqlite3_column_bytes(stmt, 0)) / MemoryLayout<Float>.size
                return Array(UnsafeBufferPointer(start: blob.assumingMemoryBound(to: Float.self), count: count))
            }
            return nil
        }
    }

    func findDuplicates() -> [DuplicateGroup] {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT path, file_name, sha256 FROM chunks GROUP BY path;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }

            var byHash: [String: [DuplicateFile]] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                let path = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                let name = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let sha = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                guard !sha.isEmpty else { continue }
                byHash[sha, default: []].append(DuplicateFile(path: path, fileName: name))
            }

            return byHash.values
                .filter { $0.count > 1 }
                .map { DuplicateGroup(kind: "exact", similarity: 1.0, files: $0.sorted { $0.path < $1.path }) }
                .sorted { $0.files.count > $1.files.count }
        }
    }

    private func buildFTSQuery(_ raw: String, requireAll: Bool = false) -> String {
        let tokens = raw.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map { String($0) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return "" }
        return tokens.map { "\"\($0)\"*" }.joined(separator: requireAll ? " AND " : " OR ")
    }
}
