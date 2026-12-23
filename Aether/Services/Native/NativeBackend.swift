import Foundation

actor NativeBackend {
    static let shared = NativeBackend()

    private let aetherDir: URL
    private let configURL: URL
    private let store: NativeIndexStore
    private let embedder = NativeEmbedder.shared

    private var indexTask: Task<Void, Never>?
    private var indexJobID = 0
    private var indexActive = false
    private var indexDone = false
    private var indexResult: IndexStats?
    private var indexError: String?

    private struct ConfigData: Codable {
        var folders: [String] = []
        var recent_searches: [String] = []
        var saved_searches: [SavedSearch] = []
        var excluded_dir_names: [String] = []
    }

    init() {
        let envDir = ProcessInfo.processInfo.environment["AETHER_DIR"]
        if let envDir, !envDir.isEmpty {
            self.aetherDir = URL(fileURLWithPath: envDir)
        } else {
            self.aetherDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aether")
        }
        self.configURL = self.aetherDir.appendingPathComponent("folders.json")
        self.store = NativeIndexStore(baseDir: self.aetherDir)
    }

    func startIfNeeded() throws {
        // Native backend runs in-process; nothing to spawn.
    }

    func stop() {
        indexTask?.cancel()
        indexTask = nil
        indexActive = false
    }

    // MARK: - Drop-in RPC interface

    func request<T: Decodable>(_ cmd: String, args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        let obj = try await dispatch(cmd: cmd, args: args)
        return try decode(obj, as: T.self)
    }

    func requestRaw<T: Decodable>(_ cmd: String, args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        let obj = try await dispatch(cmd: cmd, args: args)
        return try decode(obj, as: T.self)
    }

    func requestValue<T: Decodable>(_ cmd: String, args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        let obj = try await dispatch(cmd: cmd, args: args)
        return try decode(obj, as: T.self)
    }

    func requestVoid(_ cmd: String, args: [String: Any] = [:]) async throws {
        _ = try await dispatch(cmd: cmd, args: args)
    }

    private func decode<T: Decodable>(_ obj: Any, as type: T.Type) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: obj)
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Command Dispatch

    private func dispatch(cmd: String, args: [String: Any]) async throws -> Any {
        switch cmd {
        case "ping":
            return ["ok": true]

        case "warmup":
            embedder.warmup()
            return ["ready": true, "cached": true]

        case "load_config":
            let cfg = loadConfig()
            return [
                "folders": cfg.folders,
                "recent_searches": cfg.recent_searches,
                "saved_searches": cfg.saved_searches.map { ["name": $0.name, "query": $0.query] },
                "excluded_dir_names": cfg.excluded_dir_names,
            ]

        case "save_folder":
            if let folder = args["folder"] as? String {
                var cfg = loadConfig()
                if !cfg.folders.contains(folder) {
                    cfg.folders.append(folder)
                    saveConfig(cfg)
                }
            }
            return ["ok": true]

        case "remove_folder":
            if let folder = args["folder"] as? String {
                var cfg = loadConfig()
                cfg.folders.removeAll { $0 == folder }
                saveConfig(cfg)
            }
            return ["ok": true]

        case "delete_folder":
            if let folder = args["folder"] as? String {
                store.deleteFolder(folder)
            }
            return ["ok": true]

        case "set_excludes":
            if let names = args["excluded_dir_names"] as? [String] {
                var cfg = loadConfig()
                cfg.excluded_dir_names = names
                saveConfig(cfg)
            }
            return ["ok": true]

        case "recent_searches":
            var cfg = loadConfig()
            if let add = args["add"] as? String, !add.isEmpty {
                cfg.recent_searches.removeAll { $0 == add }
                cfg.recent_searches.insert(add, at: 0)
                if cfg.recent_searches.count > 20 {
                    cfg.recent_searches = Array(cfg.recent_searches.prefix(20))
                }
                saveConfig(cfg)
            } else if let del = args["delete"] as? String {
                cfg.recent_searches.removeAll { $0 == del }
                saveConfig(cfg)
            }
            return ["searches": cfg.recent_searches]

        case "saved_searches":
            var cfg = loadConfig()
            if let name = args["name"] as? String, let query = args["query"] as? String {
                cfg.saved_searches.removeAll { $0.name == name }
                cfg.saved_searches.append(SavedSearch(name: name, query: query))
                saveConfig(cfg)
            } else if let del = args["delete"] as? String {
                cfg.saved_searches.removeAll { $0.name == del }
                saveConfig(cfg)
            }
            return ["searches": cfg.saved_searches.map { ["name": $0.name, "query": $0.query] }]

        case "folder_stats":
            let folder = args["folder"] as? String ?? ""
            let stats = store.folderStats(for: folder)
            return [
                "indexed": stats.indexed,
                "file_count": stats.fileCount,
                "chunk_count": stats.chunkCount,
            ]

        case "folder_is_indexed":
            let folder = args["folder"] as? String ?? ""
            let stats = store.folderStats(for: folder)
            return ["indexed": stats.indexed]

        case "index_folder", "start_index_folder":
            let folder = args["folder"] as? String ?? ""
            let force = args["force"] as? Bool ?? false
            let excludes = Set((args["excluded_dir_names"] as? [String]) ?? loadConfig().excluded_dir_names)
            startIndexing(folders: [folder], force: force, excludes: excludes)
            return ["started": true, "async": true]

        case "index_all", "start_index_all":
            let folders = (args["folders"] as? [String]) ?? loadConfig().folders
            let force = args["force"] as? Bool ?? false
            let excludes = Set((args["excluded_dir_names"] as? [String]) ?? loadConfig().excluded_dir_names)
            startIndexing(folders: folders, force: force, excludes: excludes)
            return ["started": true, "async": true]

        case "index_status":
            var dict: [String: Any] = [
                "active": indexActive,
                "done": indexDone,
            ]
            if let result = indexResult {
                dict["result"] = [
                    "chunks": result.chunks,
                    "updated": result.updated,
                    "removed": result.removed,
                    "skipped": result.skipped,
                    "failed": result.failed,
                    "failed_sample": result.failedSample,
                ]
            }
            if let indexError {
                dict["error"] = indexError
            }
            return dict

        case "cancel_index":
            indexTask?.cancel()
            indexActive = false
            indexDone = true
            indexError = "Cancelled"
            return ["ok": true]

        case "index_file":
            let path = args["path"] as? String ?? ""
            let folder = (path as NSString).deletingLastPathComponent
            let status = indexSingleFile(url: URL(fileURLWithPath: path), folder: folder, force: true)
            return ["chunks": status.chunks]

        case "delete_file":
            if let path = args["path"] as? String {
                store.deletePath(path)
            }
            return ["ok": true]

        case "search":
            let query = args["query"] as? String ?? ""
            let limit = args["limit"] as? Int ?? 25
            let folder = args["folder"] as? String
            let fileType = args["file_type"] as? String
            let recentItems = parseRecentItems(args["recent_items"])
            return performSearch(query: query, limit: limit, folder: folder, fileType: fileType, recentItems: recentItems)

        case "related":
            let path = args["path"] as? String ?? ""
            let limit = args["limit"] as? Int ?? 6
            return performRelated(path: path, limit: limit)

        case "preview":
            let path = args["path"] as? String ?? ""
            let content = NativeExtractor.extract(url: URL(fileURLWithPath: path))?.text ?? ""
            return ["content": String(content.prefix(20_000))]

        case "duplicates":
            let groups = store.findDuplicates()
            return [
                "groups": groups.map { group in
                    [
                        "kind": group.kind,
                        "similarity": group.similarity,
                        "files": group.files.map { ["path": $0.path, "file_name": $0.fileName] },
                    ]
                }
            ]

        default:
            return ["ok": true]
        }
    }

    // MARK: - Config Persistence

    private func loadConfig() -> ConfigData {
        guard let data = try? Data(contentsOf: configURL),
              let decoded = try? JSONDecoder().decode(ConfigData.self, from: data)
        else {
            return ConfigData()
        }
        return decoded
    }

    private func saveConfig(_ cfg: ConfigData) {
        try? FileManager.default.createDirectory(at: aetherDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(cfg) {
            try? data.write(to: configURL, options: .atomic)
        }
    }

    // MARK: - Indexing

    private func startIndexing(folders: [String], force: Bool, excludes: Set<String>) {
        indexTask?.cancel()
        indexJobID += 1
        let jobID = indexJobID
        indexActive = true
        indexDone = false
        indexResult = nil
        indexError = nil

        let store = self.store
        let embedder = self.embedder

        indexTask = Task.detached(priority: .userInitiated) { [weak self] in
            embedder.warmup()
            let ignored = NativeExtractor.defaultIgnoredDirs.union(excludes)

            var allFiles: [(url: URL, folder: String)] = []
            var seenPaths: Set<String> = []

            for folder in folders {
                if Task.isCancelled { break }
                let folderURL = URL(fileURLWithPath: folder)
                let existing = store.indexedPaths(in: folder)
                var currentInFolder: Set<String> = []

                if let enumerator = FileManager.default.enumerator(
                    at: folderURL,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) {
                    while let item = enumerator.nextObject() as? URL {
                        if Task.isCancelled { break }
                        let name = item.lastPathComponent
                        if ignored.contains(name) {
                            enumerator.skipDescendants()
                            continue
                        }
                        guard let vals = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                              vals.isSymbolicLink != true,
                              vals.isRegularFile == true,
                              NativeExtractor.isSupportedFile(at: item)
                        else { continue }

                        let path = (item.path as NSString).standardizingPath
                        currentInFolder.insert(path)
                        if !seenPaths.contains(path) {
                            seenPaths.insert(path)
                            allFiles.append((item, (folder as NSString).standardizingPath))
                        }
                    }
                }

                // Remove deleted files
                for stale in existing where !currentInFolder.contains(stale) {
                    store.deletePath(stale)
                }
            }

            let total = allFiles.count
            var chunksCount = 0
            var updated = 0
            var skipped = 0
            var failed = 0
            var failedSample: [String] = []

            for (idx, entry) in allFiles.enumerated() {
                if Task.isCancelled {
                    await self?.finishIndexing(jobID: jobID, result: nil, error: "Cancelled")
                    return
                }

                await MainActor.run {
                    NotificationCenter.default.post(
                        name: .aetherIndexProgress,
                        object: nil,
                        userInfo: ["current": idx + 1, "total": total]
                    )
                }

                let res = Self.indexFileSync(url: entry.url, folder: entry.folder, force: force, store: store, embedder: embedder)
                chunksCount += res.chunks
                if res.updated { updated += 1 }
                else if res.skipped { skipped += 1 }
                else if res.failed {
                    failed += 1
                    if failedSample.count < 5 {
                        failedSample.append(entry.url.lastPathComponent)
                    }
                }
            }

            let stats = IndexStats(
                chunks: chunksCount,
                updated: updated,
                removed: 0,
                skipped: skipped,
                failed: failed,
                failedSample: failedSample
            )
            await self?.finishIndexing(jobID: jobID, result: stats, error: nil)
        }
    }

    private func finishIndexing(jobID: Int, result: IndexStats?, error: String?) {
        guard jobID == indexJobID else { return }
        indexResult = result
        indexError = error
        indexActive = false
        indexDone = true
        store.checkpointWAL()
    }

    private func indexSingleFile(url: URL, folder: String, force: Bool) -> (chunks: Int, updated: Bool, skipped: Bool, failed: Bool) {
        Self.indexFileSync(url: url, folder: folder, force: force, store: store, embedder: embedder)
    }

    private static func indexFileSync(
        url: URL,
        folder: String,
        force: Bool,
        store: NativeIndexStore,
        embedder: NativeEmbedder
    ) -> (chunks: Int, updated: Bool, skipped: Bool, failed: Bool) {
        let path = (url.path as NSString).standardizingPath
        let normFolder = (folder as NSString).standardizingPath
        if !force,
           let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
           let mtime = vals.contentModificationDate?.timeIntervalSince1970,
           let existing = store.fileSignature(for: path),
           abs(existing.modifiedAt - mtime) < 0.5,
           !store.needsPageBackfill(path: path)
        {
            return (0, false, true, false)
        }

        guard let doc = NativeExtractor.extract(url: url) else {
            return (0, false, false, true)
        }

        if !force, let existing = store.fileSignature(for: path), existing.sha256 == doc.sha256,
           !store.needsPageBackfill(path: path) {
            return (0, false, true, false)
        }

        let chunks = NativeExtractor.chunkTextWithPages(doc)
        guard !chunks.isEmpty else {
            return (0, false, false, true)
        }

        let fileName = url.lastPathComponent
        var records: [StoredChunkRecord] = []
        records.reserveCapacity(chunks.count)

        for (i, entry) in chunks.enumerated() {
            let chunk = entry.chunk
            let vector = embedder.embed(chunk)
            records.append(StoredChunkRecord(
                path: path,
                fileName: fileName,
                folder: normFolder,
                chunkId: i,
                content: chunk,
                fileKind: doc.fileKind,
                sha256: doc.sha256,
                sizeBytes: doc.sizeBytes,
                modifiedAt: doc.modifiedAt,
                vector: vector,
                page: entry.page
            ))
        }

        store.replaceDocument(path: path, records: records)
        return (records.count, true, false, false)
    }

    // MARK: - Hybrid RRF Search

    private func performSearch(
        query: String,
        limit: Int,
        folder: String?,
        fileType: String?,
        recentItems: [String: (count: Int, lastOpened: TimeInterval)]
    ) -> [[String: Any]] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let spec = Self.parseSearchQuery(trimmed)
        let effectiveQuery = spec.cleanQuery.isEmpty ? trimmed : spec.cleanQuery

        let lexical = store.searchLexical(query: effectiveQuery, folder: folder, limit: 80)
        // Chunks containing every query term are a much stronger signal than chunks
        // matching a few of them; fuse that list in as a separate ranking.
        let allTerms = effectiveQuery.lowercased().split { !$0.isLetter && !$0.isNumber }.count >= 2
            ? store.searchLexical(query: effectiveQuery, folder: folder, limit: 40, requireAll: true)
            : []
        // Scripts without word spaces (CJK) need a substring match; treat hits like an all-terms match.
        let hasCJK = effectiveQuery.unicodeScalars.contains {
            (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value)
        }
        let substringHits = hasCJK ? store.searchSubstring(query: effectiveQuery, folder: folder) : []
        let queryVec = embedder.embed(effectiveQuery)
        let semantic = queryVec.map { store.searchSemantic(queryVector: $0, folder: folder, limit: 80) } ?? []

        let rrfK = 60.0
        let tokens = effectiveQuery.lowercased().split { !$0.isLetter && !$0.isNumber }.map { String($0) }
        let now = Date().timeIntervalSince1970

        struct CandidateAcc {
            var path: String
            var fileName: String
            var chunkId: Int
            var content: String
            var modifiedAt: TimeInterval
            var rrf: Double = 0
            var keywordScore: Double = 0
            var semanticScore: Double = 0
            var pathScore: Double = 0
            var page: Int = 0
            /// BM25 strength relative to the best hit of its list (0...1).
            var lexicalStrength: Double = 0
            var matchesAllTerms = false
        }

        var byChunkKey: [String: CandidateAcc] = [:]

        let topBM25 = max(lexical.map(\.bm25Score).max() ?? 0, 0.0001)
        let topAllBM25 = max(allTerms.map(\.bm25Score).max() ?? 0, 0.0001)

        for (rank, item) in lexical.enumerated() {
            let key = "\(item.path)#\(item.chunkId)"
            var acc = byChunkKey[key] ?? CandidateAcc(
                path: item.path, fileName: item.fileName,
                chunkId: item.chunkId, content: item.content,
                modifiedAt: item.modifiedAt, page: item.page
            )
            acc.rrf += 1.0 / (rrfK + Double(rank + 1))
            acc.keywordScore = max(acc.keywordScore, min(2.0, 0.6 + item.bm25Score * 0.15))
            acc.lexicalStrength = max(acc.lexicalStrength, max(0, item.bm25Score) / topBM25)
            byChunkKey[key] = acc
        }

        for (rank, item) in allTerms.enumerated() {
            let key = "\(item.path)#\(item.chunkId)"
            var acc = byChunkKey[key] ?? CandidateAcc(
                path: item.path, fileName: item.fileName,
                chunkId: item.chunkId, content: item.content,
                modifiedAt: item.modifiedAt, page: item.page
            )
            acc.rrf += 1.0 / (rrfK + Double(rank + 1))
            acc.keywordScore = max(acc.keywordScore, 1.0)
            acc.matchesAllTerms = true
            acc.lexicalStrength = max(acc.lexicalStrength, max(0, item.bm25Score) / topAllBM25)
            byChunkKey[key] = acc
        }

        for (rank, item) in substringHits.enumerated() {
            let key = "\(item.path)#\(item.chunkId)"
            var acc = byChunkKey[key] ?? CandidateAcc(
                path: item.path, fileName: item.fileName,
                chunkId: item.chunkId, content: item.content,
                modifiedAt: item.modifiedAt, page: item.page
            )
            acc.rrf += 1.0 / (rrfK + Double(rank + 1))
            acc.keywordScore = max(acc.keywordScore, 1.5)
            acc.matchesAllTerms = true
            acc.lexicalStrength = max(acc.lexicalStrength, 1.0)
            byChunkKey[key] = acc
        }

        for (rank, item) in semantic.enumerated() {
            let key = "\(item.path)#\(item.chunkId)"
            var acc = byChunkKey[key] ?? CandidateAcc(
                path: item.path, fileName: item.fileName,
                chunkId: item.chunkId, content: item.content,
                modifiedAt: item.modifiedAt, page: item.page
            )
            acc.rrf += 1.0 / (rrfK + Double(rank + 1))
            acc.semanticScore = max(acc.semanticScore, item.similarity)
            byChunkKey[key] = acc
        }

        // Deduplicate by file path, keeping highest-scoring chunk
        var bestByPath: [String: (score: Double, acc: CandidateAcc)] = [:]
        for (_, var acc) in byChunkKey {
            let ext = (acc.fileName as NSString).pathExtension.lowercased()
            if let fileType, fileType != "all", !matchesFileType(ext: ext, filter: fileType) {
                continue
            }
            if let kindFilter = spec.kind {
                if ["docs", "code", "data", "images"].contains(kindFilter) {
                    if !matchesFileType(ext: ext, filter: kindFilter) { continue }
                } else if ext != kindFilter {
                    continue
                }
            }
            if let inFolder = spec.inFolder, !acc.path.lowercased().contains("/\(inFolder)") {
                continue
            }
            if let afterTimestamp = spec.afterTimestamp, acc.modifiedAt < afterTimestamp {
                continue
            }
            if !spec.exactPhrases.isEmpty {
                let hayContent = acc.content.lowercased()
                let hayName = acc.fileName.lowercased()
                let allMatch = spec.exactPhrases.allSatisfy { phrase in
                    hayContent.contains(phrase) || hayName.contains(phrase)
                }
                if !allMatch { continue }
            }

            let lowerName = acc.fileName.lowercased()
            let lowerPath = acc.path.lowercased()
            var bonus = 0.0
            for tok in tokens where !tok.isEmpty {
                if lowerName.contains(tok) {
                    bonus += 0.35
                    acc.keywordScore = max(acc.keywordScore, 1.0)
                }
                if lowerPath.contains("/\(tok)") {
                    acc.pathScore = max(acc.pathScore, 0.12)
                    bonus += 0.08
                }
            }
            if lowerName == trimmed.lowercased() || (lowerName as NSString).deletingPathExtension.lowercased() == trimmed.lowercased() {
                bonus += 0.5
            }

            if let recent = recentItems[acc.path] {
                let ageDays = max(0, (now - recent.lastOpened) / 86_400.0)
                let decay = pow(0.5, ageDays / 14.0)
                bonus += min(0.10, 0.03 * Double(recent.count) * decay)
            }

            // Rank-only fusion differs by ~0.007 per position, so a weak semantic score used to
            // decide the order. Weigh how strongly the text matched, and reward chunks that
            // contain every query term.
            let finalScore = acc.rrf * 25.0 + acc.keywordScore * 0.25 + acc.semanticScore * 0.45 + acc.lexicalStrength * 0.5 + (acc.matchesAllTerms ? 0.3 : 0) + bonus
            if let current = bestByPath[acc.path], current.score >= finalScore {
                continue
            }
            bestByPath[acc.path] = (finalScore, acc)
        }

        let sorted = bestByPath.values
            .sorted { $0.score > $1.score }
            .prefix(limit)

        return sorted.map { entry in
            let acc = entry.acc
            return [
                "path": acc.path,
                "file_name": acc.fileName,
                "chunk_id": acc.chunkId,
                "content": acc.content,
                "final_score": min(1.0, entry.score),
                "match_snippet": makeSnippet(content: acc.content, tokens: tokens),
                "keyword_score": acc.keywordScore,
                "semantic_score": acc.semanticScore,
                "path_score": acc.pathScore,
                "page": acc.page,
            ]
        }
    }

    private func performRelated(path: String, limit: Int) -> [[String: Any]] {
        guard let vec = store.vectorForPath(path) else { return [] }
        let candidates = store.searchSemantic(queryVector: vec, folder: nil, limit: limit * 3)
        var seen: Set<String> = [path]
        var results: [[String: Any]] = []
        for c in candidates where !seen.contains(c.path) {
            seen.insert(c.path)
            results.append([
                "path": c.path,
                "file_name": c.fileName,
                "chunk_id": c.chunkId,
                "content": c.content,
                "final_score": c.similarity,
                "match_snippet": String(c.content.prefix(130)).replacingOccurrences(of: "\n", with: " "),
                "keyword_score": 0.0,
                "semantic_score": c.similarity,
                "path_score": 0.0,
            ])
            if results.count >= limit { break }
        }
        return results
    }

    private func makeSnippet(content: String, tokens: [String], length: Int = 140) -> String {
        let lower = content.lowercased()
        var pos: String.Index?
        for tok in tokens where !tok.isEmpty {
            if let range = lower.range(of: tok) {
                pos = range.lowerBound
                break
            }
        }
        guard let pos else {
            return String(content.prefix(length)).replacingOccurrences(of: "\n", with: " ")
        }
        let offset = content.distance(from: content.startIndex, to: pos)
        let startOffset = max(0, offset - 50)
        let startIdx = content.index(content.startIndex, offsetBy: startOffset)
        let endIdx = content.index(startIdx, offsetBy: length, limitedBy: content.endIndex) ?? content.endIndex
        let excerpt = String(content[startIdx..<endIdx]).replacingOccurrences(of: "\n", with: " ")
        let prefix = startOffset > 0 ? "…" : ""
        let suffix = endIdx < content.endIndex ? "…" : ""
        return prefix + excerpt + suffix
    }

    private func parseRecentItems(_ raw: Any?) -> [String: (count: Int, lastOpened: TimeInterval)] {
        guard let list = raw as? [[String: Any]] else { return [:] }
        var map: [String: (Int, TimeInterval)] = [:]
        for item in list {
            if let path = item["path"] as? String {
                let count = item["open_count"] as? Int ?? 1
                let last = item["last_opened_at"] as? TimeInterval ?? 0
                map[path] = (count, last)
            }
        }
        return map
    }

    private struct SearchQuerySpec {
        let cleanQuery: String
        let kind: String?
        let inFolder: String?
        let afterTimestamp: TimeInterval?
        let exactPhrases: [String]
    }

    private static func parseSearchQuery(_ raw: String) -> SearchQuerySpec {
        var remaining = raw
        var phrases: [String] = []

        // Extract quoted phrases "..."
        while let start = remaining.firstIndex(of: "\"") {
            let afterStart = remaining.index(after: start)
            guard let end = remaining[afterStart...].firstIndex(of: "\"") else { break }
            let phrase = String(remaining[afterStart..<end]).trimmingCharacters(in: .whitespaces).lowercased()
            if !phrase.isEmpty { phrases.append(phrase) }
            remaining.replaceSubrange(start...end, with: " ")
        }

        var kind: String?
        var inFolder: String?
        var afterTs: TimeInterval?
        var terms: [String] = []

        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        dateFmt.dateFormat = "yyyy-MM-dd"

        for token in remaining.split(whereSeparator: \.isWhitespace).map(String.init) {
            let lower = token.lowercased()
            if lower.hasPrefix("kind:"), lower.count > 5 {
                kind = String(lower.dropFirst(5))
            } else if lower.hasPrefix("in:"), lower.count > 3 {
                inFolder = String(lower.dropFirst(3))
            } else if lower.hasPrefix("after:"), lower.count > 6 {
                let dateStr = String(lower.dropFirst(6))
                if let date = dateFmt.date(from: dateStr) {
                    afterTs = date.timeIntervalSince1970
                }
            } else {
                terms.append(token)
            }
        }

        let clean = (terms + phrases).joined(separator: " ")
        return SearchQuerySpec(cleanQuery: clean, kind: kind, inFolder: inFolder, afterTimestamp: afterTs, exactPhrases: phrases)
    }

    private func matchesFileType(ext: String, filter: String) -> Bool {
        switch filter {
        case "docs":
            return ["pdf", "docx", "pages", "xlsx", "pptx", "txt", "md", "rtf", "eml"].contains(ext)
        case "code":
            return ["py", "swift", "js", "ts", "tsx", "jsx", "html", "css", "rs", "go", "java", "kt", "c", "cpp", "h", "hpp", "m", "mm", "rb", "php", "sh", "yaml", "yml", "toml", "xml", "sql", "r", "scala", "vue", "svelte", "json", "md", "txt"].contains(ext)
        case "data":
            return ["csv", "log", "json", "tsv", "parquet"].contains(ext)
        case "images":
            return ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tif", "tiff", "heic"].contains(ext)
        default:
            return true
        }
    }
}
