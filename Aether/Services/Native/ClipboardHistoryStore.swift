import AppKit
import Foundation
import SQLite3

struct ClipboardEntry: Identifiable, Hashable {
    let id: Int64
    let content: String
    let copiedAt: TimeInterval

    var preview: String {
        content.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
    }
}

private let CLIP_SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class ClipboardHistoryStore: @unchecked Sendable {
    static let shared = ClipboardHistoryStore()

    private let queue = DispatchQueue(label: "com.aether.clipboard", qos: .utility)
    private var db: OpaquePointer?
    private var timer: Timer?
    private var isScreenAsleep = false
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private let maxEntries = 100
    private let maxContentBytes = 100_000

    init() {
        let envDir = ProcessInfo.processInfo.environment["AETHER_DIR"]
        let baseDir = (envDir?.isEmpty == false)
            ? URL(fileURLWithPath: envDir!)
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aether")
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let dbPath = baseDir.appendingPathComponent("clipboard.sqlite").path
        queue.sync {
            if sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK {
                sqlite3_exec(db, """
                CREATE TABLE IF NOT EXISTS clipboard_history (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    content TEXT NOT NULL UNIQUE,
                    copied_at REAL NOT NULL
                );
                """, nil, nil, nil)
            }
        }
    }

    deinit {
        timer?.invalidate()
        if let sleepObserver { NotificationCenter.default.removeObserver(sleepObserver) }
        if let wakeObserver { NotificationCenter.default.removeObserver(wakeObserver) }
        if let db { sqlite3_close(db) }
    }

    @MainActor
    func startMonitoring() {
        guard timer == nil else { return }
        lastChangeCount = NSPasteboard.general.changeCount

        let wsCenter = NSWorkspace.shared.notificationCenter
        sleepObserver = wsCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isScreenAsleep = true
        }
        wakeObserver = wsCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isScreenAsleep = false
        }

        let t = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            guard let self, !self.isScreenAsleep else { return }
            self.checkPasteboard()
        }
        t.tolerance = 1.5
        timer = t
    }

    @MainActor
    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let sleepObserver { wsCenter.removeObserver(sleepObserver); self.sleepObserver = nil }
        if let wakeObserver { wsCenter.removeObserver(wakeObserver); self.wakeObserver = nil }
    }

    private func checkPasteboard() {
        let pb = NSPasteboard.general
        let currentCount = pb.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        guard let text = pb.string(forType: .string) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, text.utf8.count <= maxContentBytes else { return }

        record(text)
    }

    func record(_ content: String) {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, content.utf8.count <= maxContentBytes else { return }
        let now = Date().timeIntervalSince1970
        queue.async { [weak self] in
            guard let self, let db = self.db else { return }
            let sql = """
            INSERT INTO clipboard_history (content, copied_at) VALUES (?, ?)
            ON CONFLICT(content) DO UPDATE SET copied_at = excluded.copied_at;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, content, -1, CLIP_SQLITE_TRANSIENT)
                sqlite3_bind_double(stmt, 2, now)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)

            let pruneSQL = """
            DELETE FROM clipboard_history WHERE id NOT IN (
                SELECT id FROM clipboard_history ORDER BY copied_at DESC LIMIT ?
            );
            """
            var pruneStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, pruneSQL, -1, &pruneStmt, nil) == SQLITE_OK {
                sqlite3_bind_int(pruneStmt, 1, Int32(self.maxEntries))
                sqlite3_step(pruneStmt)
            }
            sqlite3_finalize(pruneStmt)
        }
    }

    func search(_ query: String, limit: Int = 10) -> [ClipboardEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return queue.sync {
            guard let db else { return [] }
            let sql = "SELECT id, content, copied_at FROM clipboard_history ORDER BY copied_at DESC LIMIT 100;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }

            var out: [ClipboardEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = sqlite3_column_int64(stmt, 0)
                let content = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let ts = sqlite3_column_double(stmt, 2)
                if q.isEmpty || content.lowercased().contains(q) {
                    out.append(ClipboardEntry(id: id, content: content, copiedAt: ts))
                    if out.count >= limit { break }
                }
            }
            return out
        }
    }

    static func copyToPasteboard(_ entry: ClipboardEntry) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(entry.content, forType: .string)
    }
}
