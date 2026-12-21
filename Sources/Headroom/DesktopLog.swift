import Foundation

/// What Claude Desktop's own log says about its Code sessions: which have a turn
/// running, and which a team switch just stopped.
///
/// Desktop keeps no other record of this outside the app (the session files on disk
/// lag behind a running turn), so this reads `~/Library/Logs/Claude/main.log`. That
/// is Desktop's internal log and its wording can change with an update; `isReadable`
/// says when the lines these rely on have stopped showing up, so callers can say so
/// instead of acting on nothing.
enum DesktopLog {
    static let file = AppHome.url.appendingPathComponent("Library/Logs/Claude/main.log")

    /// A turn starts with "Sending message to session <id>" and ends with
    /// "[Stop hook] Query completed for session <id>", or the session being torn down.
    private static let turnStart = try! NSRegularExpression(pattern: #"Sending message to session (local_[A-Za-z0-9-]+)"#)
    private static let turnEnd = try! NSRegularExpression(pattern: #"Query completed for session (local_[A-Za-z0-9-]+)"#)
    /// "[CCD] Session <id> torn down with 2 live task(s) — settling as stopped (exited)"
    private static let tornDown = try! NSRegularExpression(pattern: #"Session (local_[A-Za-z0-9-]+) torn down with (\d+) live task"#)

    /// A turn open this long without an end is taken as lost (a crash), not running.
    static let turnGivesUpAfter: TimeInterval = 6 * 3600

    struct Line {
        let at: Date
        let text: String
    }

    /// The log's last few megabytes, oldest first; enough for a working day of turns.
    static func recent(bytes: Int = 6_000_000) -> [Line] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
        guard let data = try? handle.readToEnd() else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        return text.split(separator: "\n", omittingEmptySubsequences: true).compactMap { raw in
            // "2026-12-21 14:40:23 [info] …"
            guard raw.count > 20, let at = stamp.date(from: String(raw.prefix(19))) else { return nil }
            return Line(at: at, text: String(raw.dropFirst(20)))
        }
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// Sessions with a turn running now.
    static func busySessions(in lines: [Line]? = nil, now: Date = Date()) -> Set<String> {
        var open: [String: Date] = [:]
        for line in lines ?? recent() {
            if let id = match(turnStart, line.text) { open[id] = line.at }
            else if let id = match(turnEnd, line.text) ?? match(tornDown, line.text) { open[id] = nil }
        }
        return Set(open.filter { now.timeIntervalSince($0.value) < turnGivesUpAfter }.keys)
    }

    /// Sessions a team switch stopped mid-task since `since`, in log order.
    static func interruptedSessions(since: Date, in lines: [Line]? = nil) -> [String] {
        var ids: [String] = []
        for line in lines ?? recent() where line.at >= since.addingTimeInterval(-1) {
            guard let id = match(tornDown, line.text), !ids.contains(id) else { continue }
            ids.append(id)
        }
        return ids
    }

    /// Whether the log still has the turn lines this depends on. False after a Desktop
    /// update changed them, or when there is no log.
    static func isReadable(_ lines: [Line]? = nil) -> Bool {
        (lines ?? recent()).contains { match(turnEnd, $0.text) != nil }
    }

    /// Every session id the recent log mentions.
    static func knownSessions() -> Set<String> {
        let any = try! NSRegularExpression(pattern: #"(local_[A-Za-z0-9-]{8,})"#)
        var ids = Set<String>()
        for line in recent() { if let id = match(any, line.text) { ids.insert(id) } }
        return ids
    }

    /// A session outside `excluding` that started a turn at or after `since` — how
    /// Headroom tells that the draft it opened was sent.
    static func turnStarted(since: Date, excluding: Set<String> = []) -> String? {
        for line in recent(bytes: 400_000) where line.at >= since.addingTimeInterval(-1) {
            if let id = match(turnStart, line.text), !excluding.contains(id) { return id }
        }
        return nil
    }

    private static func match(_ regex: NSRegularExpression, _ text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = regex.firstMatch(in: text, range: range), let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }
}
