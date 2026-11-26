import Foundation
import Observation

enum LogLevel: Int, Codable, CaseIterable, Comparable {
    case error = 0
    case info = 1
    case debug = 2
    case trace = 3

    static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .error: String(localized: "Error")
        case .info: String(localized: "Info")
        case .debug: String(localized: "Debug")
        case .trace: String(localized: "Trace")
        }
    }
}

enum LogSource: String, Codable {
    case app
    case auth
    case tunnel

    var title: String {
        switch self {
        case .app: String(localized: "app")
        case .auth: String(localized: "sign-in")
        case .tunnel: String(localized: "tunnel")
        }
    }
}

struct LogEntry: Identifiable, Hashable {
    let id: Int
    let date: Date
    let level: LogLevel
    let source: LogSource
    let message: String

    var formatted: String {
        "\(LogEntry.timestampFormatter.string(from: date)) | \(source.rawValue) | \(message)"
    }

    static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()
}

enum Redactor {
    private static let rules: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: #"(https?://[^\s?'"]+)\?[^\s'"]+"#), "$1?<redacted>"),
        (try! NSRegularExpression(pattern: #"(?i)(set-cookie|cookie)\s*:\s*[^\r\n]+"#), "$1: <redacted>"),
        (try! NSRegularExpression(pattern: #"(?i)(webvpn|webvpnc|DSID|SVPNCOOKIE|authcookie|portal-userauthcookie)=[^;\s&]+"#), "$1=<redacted>"),
    ]

    static func redact(_ text: String) -> String {
        var result = text
        for (regex, template) in rules {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        return result
    }
}

@MainActor
@Observable
final class LogStore {
    private(set) var entries: [LogEntry] = []
    var minimumLevel: LogLevel = .info

    private var nextID = 0
    private let capacity = 20_000
    private let fileLogger = RotatingFileLogger()

    nonisolated func post(_ message: String, level: LogLevel = .info, source: LogSource = .app) {
        let date = Date()
        Task { @MainActor in
            self.append(message, level: level, source: source, date: date)
        }
    }

    func append(_ message: String, level: LogLevel = .info, source: LogSource = .app, date: Date = Date()) {
        let cleaned = Redactor.redact(message.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !cleaned.isEmpty, level <= minimumLevel else { return }
        let entry = LogEntry(id: nextID, date: date, level: level, source: source, message: cleaned)
        nextID += 1
        entries.append(entry)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        fileLogger.write(entry.formatted)
    }

    func clear() {
        entries.removeAll()
    }

    func text(for selection: Set<LogEntry.ID>? = nil) -> String {
        let chosen = selection.map { ids in entries.filter { ids.contains($0.id) } } ?? entries
        return chosen.map(\.formatted).joined(separator: "\n")
    }

    var logDirectory: URL { fileLogger.directory }
}

final class RotatingFileLogger: @unchecked Sendable {
    let directory: URL
    private let fileURL: URL
    private let queue = DispatchQueue(label: "io.github.davidnum.splitconnect.filelog")
    private let maxSize: UInt64 = 1_048_576
    private let maxFiles = 5
    private var handle: FileHandle?

    init() {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        directory = library.appendingPathComponent("Logs/SplitConnect", isDirectory: true)
        fileURL = directory.appendingPathComponent("splitconnect.log")
    }

    func write(_ line: String) {
        queue.async { [self] in
            do {
                try prepare()
                handle?.write(Data((line + "\n").utf8))
                try rotateIfNeeded()
            } catch {
                handle = nil
            }
        }
    }

    private func prepare() throws {
        guard handle == nil else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try FileHandle(forWritingTo: fileURL)
        try handle?.seekToEnd()
    }

    private func rotateIfNeeded() throws {
        guard let handle, try handle.offset() >= maxSize else { return }
        try handle.close()
        self.handle = nil
        let manager = FileManager.default
        for index in stride(from: maxFiles - 1, through: 1, by: -1) {
            let source = directory.appendingPathComponent("splitconnect.\(index).log")
            let target = directory.appendingPathComponent("splitconnect.\(index + 1).log")
            if manager.fileExists(atPath: source.path) {
                try? manager.removeItem(at: target)
                try manager.moveItem(at: source, to: target)
            }
        }
        try manager.moveItem(at: fileURL, to: directory.appendingPathComponent("splitconnect.1.log"))
    }
}
