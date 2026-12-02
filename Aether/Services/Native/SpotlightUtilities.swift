import AppKit
import Foundation

struct InstalledApp: Identifiable, Hashable {
    let name: String
    let path: String
    var id: String { path }
}

final class AppLauncherService: @unchecked Sendable {
    static let shared = AppLauncherService()

    private let lock = NSLock()
    private var cachedApps: [InstalledApp] = []
    private var lastScan: Date = .distantPast

    func refreshIfNeeded() {
        lock.lock()
        let needsScan = cachedApps.isEmpty || Date().timeIntervalSince(lastScan) > 120
        lock.unlock()
        guard needsScan else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let apps = Self.scanApplications()
            guard let self else { return }
            self.lock.lock()
            self.cachedApps = apps
            self.lastScan = Date()
            self.lock.unlock()
        }
    }

    func matching(_ query: String, limit: Int = 4) -> [InstalledApp] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        refreshIfNeeded()

        lock.lock()
        let snapshot = cachedApps
        lock.unlock()

        var scored: [(score: Int, app: InstalledApp)] = []
        for app in snapshot {
            let lower = app.name.lowercased()
            if lower == q {
                scored.append((100, app))
            } else if lower.hasPrefix(q) {
                scored.append((80, app))
            } else if lower.contains(q) {
                scored.append((50, app))
            }
        }
        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending
        }
        return Array(scored.prefix(limit).map(\.app))
    }

    static func launch(_ app: InstalledApp) {
        let url = URL(fileURLWithPath: app.path)
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    private static func scanApplications() -> [InstalledApp] {
        let roots = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            NSHomeDirectory() + "/Applications",
        ]
        var seen: Set<String> = []
        var apps: [InstalledApp] = []
        let fm = FileManager.default

        for root in roots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for entry in entries where entry.hasSuffix(".app") {
                let full = (root as NSString).appendingPathComponent(entry)
                guard !seen.contains(full) else { continue }
                seen.insert(full)
                let name = (entry as NSString).deletingPathExtension
                apps.append(InstalledApp(name: name, path: full))
            }
        }
        return apps
    }
}

struct QuickCalcResult: Equatable {
    let expression: String
    let formattedValue: String
    let subtitle: String
}

enum QuickCalculator {
    static func evaluate(_ raw: String) -> QuickCalcResult? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120 else { return nil }

        if let unit = evaluateUnitConversion(trimmed) {
            return unit
        }

        // Require at least one operator or function so plain numbers don't trigger calculator.
        let hasOperator = trimmed.contains(where: { "+-*/%^()".contains($0) })
        guard hasOperator else { return nil }

        var parser = MathParser(trimmed)
        guard let value = parser.parseExpression(), parser.atEnd(), value.isFinite else {
            return nil
        }

        let formatted = formatNumber(value)
        return QuickCalcResult(expression: trimmed, formattedValue: formatted, subtitle: "Calculator · Return to copy")
    }

    private static func formatNumber(_ value: Double) -> String {
        if abs(value.rounded() - value) < 1e-9, abs(value) < 1e15 {
            return String(Int64(value.rounded()))
        }
        return String(format: "%.6g", value)
    }

    private static func evaluateUnitConversion(_ raw: String) -> QuickCalcResult? {
        let lower = raw.lowercased()
        let parts = lower.components(separatedBy: " to ")
        guard parts.count == 2 else { return nil }
        let lhs = parts[0].trimmingCharacters(in: .whitespaces)
        let targetUnit = parts[1].trimmingCharacters(in: .whitespaces)

        let tokens = lhs.split(separator: " ", maxSplits: 1).map(String.init)
        guard tokens.count == 2, let val = Double(tokens[0]) else { return nil }
        let srcUnit = tokens[1].trimmingCharacters(in: .whitespaces)

        let result: (Double, String)? = switch (srcUnit, targetUnit) {
        case ("km", "mi"), ("km", "miles"): (val * 0.621371, "mi")
        case ("mi", "km"), ("miles", "km"): (val / 0.621371, "km")
        case ("kg", "lb"), ("kg", "lbs"): (val * 2.20462, "lb")
        case ("lb", "kg"), ("lbs", "kg"): (val / 2.20462, "kg")
        case ("c", "f"): (val * 9.0 / 5.0 + 32.0, "°F")
        case ("f", "c"): ((val - 32.0) * 5.0 / 9.0, "°C")
        case ("gb", "mb"): (val * 1024.0, "MB")
        case ("mb", "gb"): (val / 1024.0, "GB")
        default: nil
        }

        guard let (converted, label) = result, converted.isFinite else { return nil }
        return QuickCalcResult(
            expression: raw,
            formattedValue: "\(formatNumber(converted)) \(label)",
            subtitle: "Unit converter · Return to copy"
        )
    }
}

private struct MathParser {
    private let chars: [Character]
    private var idx = 0

    init(_ input: String) {
        self.chars = Array(input)
    }

    mutating func atEnd() -> Bool {
        skipSpaces()
        return idx >= chars.count
    }

    mutating func parseExpression() -> Double? {
        guard var left = parseTerm() else { return nil }
        while true {
            skipSpaces()
            guard idx < chars.count else { break }
            let op = chars[idx]
            if op == "+" || op == "-" {
                idx += 1
                guard let right = parseTerm() else { return nil }
                left = op == "+" ? left + right : left - right
            } else {
                break
            }
        }
        return left
    }

    private mutating func parseTerm() -> Double? {
        guard var left = parsePower() else { return nil }
        while true {
            skipSpaces()
            guard idx < chars.count else { break }
            let op = chars[idx]
            if op == "*" || op == "/" || op == "%" {
                idx += 1
                guard let right = parsePower() else { return nil }
                if op == "*" { left *= right }
                else if op == "/" {
                    guard abs(right) > 1e-12 else { return nil }
                    left /= right
                } else {
                    guard abs(right) > 1e-12 else { return nil }
                    left = left.truncatingRemainder(dividingBy: right)
                }
            } else {
                break
            }
        }
        return left
    }

    private mutating func parsePower() -> Double? {
        guard let base = parseUnary() else { return nil }
        skipSpaces()
        if idx < chars.count, chars[idx] == "^" {
            idx += 1
            guard let exp = parsePower() else { return nil }
            return pow(base, exp)
        }
        return base
    }

    private mutating func parseUnary() -> Double? {
        skipSpaces()
        guard idx < chars.count else { return nil }
        if chars[idx] == "-" {
            idx += 1
            return parseUnary().map { -$0 }
        }
        if chars[idx] == "+" {
            idx += 1
            return parseUnary()
        }
        return parsePrimary()
    }

    private mutating func parsePrimary() -> Double? {
        skipSpaces()
        guard idx < chars.count else { return nil }
        if chars[idx] == "(" {
            idx += 1
            guard let val = parseExpression() else { return nil }
            skipSpaces()
            guard idx < chars.count, chars[idx] == ")" else { return nil }
            idx += 1
            return val
        }
        let start = idx
        var sawDigit = false
        var sawDot = false
        while idx < chars.count {
            let c = chars[idx]
            if c.isNumber {
                sawDigit = true
                idx += 1
            } else if c == "." && !sawDot {
                sawDot = true
                idx += 1
            } else {
                break
            }
        }
        guard sawDigit else { return nil }
        return Double(String(chars[start..<idx]))
    }

    private mutating func skipSpaces() {
        while idx < chars.count, chars[idx].isWhitespace {
            idx += 1
        }
    }
}

struct SystemCommandItem: Identifiable, Hashable {
    enum Kind: String {
        case openWorkspace
        case findDuplicates
        case toggleDarkMode
        case openSettings
        case lockScreen
    }

    let kind: Kind
    let title: String
    let subtitle: String
    let systemImage: String

    var id: String { kind.rawValue }

    static let all: [SystemCommandItem] = [
        SystemCommandItem(kind: .openWorkspace, title: "Open Workspace", subtitle: "Full 3-pane browser & preview", systemImage: "sidebar.left"),
        SystemCommandItem(kind: .findDuplicates, title: "Find Duplicate Files", subtitle: "Scan indexed folders for duplicates", systemImage: "doc.on.doc"),
        SystemCommandItem(kind: .toggleDarkMode, title: "Toggle Appearance", subtitle: "Switch light / dark theme", systemImage: "circle.lefthalf.filled"),
        SystemCommandItem(kind: .openSettings, title: "Open Settings", subtitle: "Search engine, hotkey, & index health", systemImage: "gearshape"),
        SystemCommandItem(kind: .lockScreen, title: "Sleep Display", subtitle: "Lock or sleep Mac display", systemImage: "lock"),
    ]

    static func matching(_ query: String) -> [SystemCommandItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard q.count >= 2 else { return [] }
        return all.filter { $0.title.lowercased().contains(q) || $0.subtitle.lowercased().contains(q) }
    }
}
