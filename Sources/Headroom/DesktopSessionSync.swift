import Foundation

/// Keeps Claude Desktop's Code sessions on show in every team you switch to.
///
/// Desktop files session records per team —
/// `claude-code-sessions/<account>/<org>/local_<id>.json` — and its sidebar lists only
/// the current team's folder. Transcripts live in `~/.claude/projects` and are shared,
/// so a copy of the record is all another team needs for the session to appear there.
///
/// One-way mirror, from the team Desktop is on now into the other teams' folders. It
/// never writes into the current team's folder — the running app holds that one in
/// memory — so Desktop needs no restart: by the time you switch, the copies are there.
/// Archived sessions aren't spread (a copy that already exists still gets updated),
/// deletions follow, and a copy that is newer than its source is left alone.
///
/// This is Desktop's internal layout and may change with an app update; when it can't
/// be found the pass fails with a reason instead of guessing.
enum DesktopSessionSync {

    static var enabled: Bool { Settings.shared.syncDesktopSessions }

    // MARK: - Scheduling

    private static var configWatcher: FileWatcher?
    private static var sourceWatcher: FileWatcher?
    private static var watchedSource: String?
    private static var timer: Timer?
    /// Why the last pass couldn't run; nil once one has. Main thread only.
    private(set) static var lastFailure: String?

    /// Run exactly when the toggle is on and the client is Desktop.
    static func reconcile() {
        enabled && ClaudeClient.current == .desktop ? start() : stop()
    }

    private static func start() {
        guard timer == nil else { return }
        // A team switch changes which folder is the source.
        configWatcher = FileWatcher(path: DesktopApp.configFile.path) {
            watchSource()
            kick()
        }
        // Directory events cover records being added, replaced and removed; the timer
        // covers a record rewritten in place, which a directory watch doesn't see.
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            watchSource()
            kick()
        }
        watchSource()
        kick()
    }

    static func stop() {
        timer?.invalidate()
        timer = nil
        configWatcher = nil
        sourceWatcher = nil
        watchedSource = nil
        lastFailure = nil
    }

    private static func watchSource() {
        let path = (try? locate().get())?.source.path
        guard path != watchedSource else { return }
        watchedSource = path
        sourceWatcher = path.map { FileWatcher(path: $0) { kick() } }
    }

    private static let queue = DispatchQueue(label: "dev.popring.headroom.session-sync", qos: .utility)
    private static let lock = NSLock()
    private static var queued = false

    /// Triggers arrive in bursts (Desktop touches many records at once); one queued pass
    /// covers them all, and one that arrives mid-pass queues the next.
    private static func kick() {
        lock.lock()
        let alreadyQueued = queued
        queued = true
        lock.unlock()
        guard !alreadyQueued else { return }
        queue.async {
            lock.lock()
            queued = false
            lock.unlock()
            let result = run(apply: true)
            DispatchQueue.main.async {
                if case .failure(let failure) = result { lastFailure = failure.reason } else { lastFailure = nil }
            }
        }
    }

    /// One pass right now, waiting for it — before Headroom switches Desktop's team, so
    /// the target already lists every session, not just those the last background pass
    /// (up to a minute old) caught. On the same queue as `kick`, so the two never overlap.
    /// Off the main thread only; does nothing with the toggle off.
    @discardableResult
    static func syncNow() -> Result<Report, Failure>? {
        guard enabled, ClaudeClient.current == .desktop else { return nil }
        let result = queue.sync { run(apply: true) }
        DispatchQueue.main.async {
            if case .failure(let failure) = result { lastFailure = failure.reason } else { lastFailure = nil }
        }
        return result
    }

    // MARK: - One pass

    struct Report {
        /// The team mirrored from.
        let source: String
        var teams: [(org: String, copied: Int, removed: Int)] = []
    }

    struct Failure: Error {
        let reason: String
    }

    /// Mirror once. `apply: false` touches nothing and reports what a real pass would do.
    static func run(apply: Bool) -> Result<Report, Failure> {
        let fm = FileManager.default
        let place: (accountDir: URL, source: URL)
        switch locate() {
        case .success(let found): place = found
        case .failure(let failure): return .failure(failure)
        }
        let source = place.source
        guard let names = try? fm.contentsOfDirectory(atPath: source.path) else {
            return .failure(Failure(reason: L("读不了 \(source.path)", "can't read \(source.path)")))
        }
        let records = names.filter { identifier(in: $0, prefix: "local_", suffix: ".json") != nil }
        let deleted = names.compactMap { identifier(in: $0, prefix: "deleted_", suffix: "") }
        // Desktop's own list of archived sessions; saves opening hundreds of records.
        let archived = readIndex(source)

        let others = ((try? fm.contentsOfDirectory(
            at: place.accountDir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? [])
            .filter { url in
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return values?.isDirectory == true && values?.isSymbolicLink != true
                    && url.lastPathComponent != source.lastPathComponent
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var report = Report(source: source.lastPathComponent)
        for dest in others {
            var index = readIndex(dest)
            let indexBefore = index
            var copied = 0, removed = 0

            for name in records {
                let stem = String(name.dropLast(".json".count))
                let from = source.appendingPathComponent(name)
                let target = dest.appendingPathComponent(name)
                let exists = fm.fileExists(atPath: target.path)
                if !exists {
                    if archived.contains(stem) { continue }      // stale: don't spread it
                } else if sameFile(from, target) {
                    continue
                }
                guard let record = readObject(from) else { continue }   // mid-write or damaged; next pass gets it
                if exists, activity(readObject(target)) > activity(record) { continue }
                if apply {
                    do { try copyAtomically(from, to: target) } catch { continue }
                }
                if record["isArchived"] as? Bool == true { index.insert(stem) } else { index.remove(stem) }
                copied += 1
            }

            for id in deleted {
                let target = dest.appendingPathComponent("local_\(id).json")
                guard fm.fileExists(atPath: target.path) else { continue }
                if apply {
                    try? fm.removeItem(at: target)
                    // The tombstone is what tells Desktop the session was deleted, not just missing.
                    try? copyAtomically(source.appendingPathComponent("deleted_\(id)"),
                                        to: dest.appendingPathComponent("deleted_\(id)"))
                }
                index.remove("local_\(id)")
                removed += 1
            }

            if apply, index != indexBefore { writeIndex(dest, index) }
            if copied > 0 || removed > 0 {
                report.teams.append((dest.lastPathComponent, copied, removed))
            }
        }
        return .success(report)
    }

    /// The signed-in account's folder and, in it, the current team's.
    private static func locate() -> Result<(accountDir: URL, source: URL), Failure> {
        guard let state = DesktopApp.state(), let account = state.accountUuid else {
            return .failure(Failure(reason: L(
                "Claude 桌面端的 config.json 里没有当前账号或 team",
                "Claude Desktop's config.json has no current account or team")))
        }
        let accountDir = DesktopApp.dataDir
            .appendingPathComponent("claude-code-sessions")
            .appendingPathComponent(account)
        let source = accountDir.appendingPathComponent(state.orgUuid)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir), isDir.boolValue else {
            return .failure(Failure(reason: L(
                "找不到当前 team 的会话目录 \(source.path)",
                "the current team has no session folder at \(source.path)")))
        }
        return .success((accountDir, source))
    }

    // MARK: - Desktop's files

    private static let idCharacters = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")

    /// The id in `<prefix><id><suffix>`, or nil when the name is something else (Desktop's
    /// own temp files, the index, ours).
    private static func identifier(in name: String, prefix: String, suffix: String) -> String? {
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        let id = name.dropFirst(prefix.count).dropLast(suffix.count)
        guard !id.isEmpty, id.unicodeScalars.allSatisfy(idCharacters.contains) else { return nil }
        return String(id)
    }

    private static func readObject(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func activity(_ record: [String: Any]?) -> Double {
        (record?["lastActivityAt"] as? NSNumber)?.doubleValue ?? 0
    }

    /// Size and whole-second mtime: copies keep the source's mtime, so an unchanged one
    /// is recognised without reading it.
    private static func sameFile(_ a: URL, _ b: URL) -> Bool {
        let fm = FileManager.default
        guard let x = try? fm.attributesOfItem(atPath: a.path),
              let y = try? fm.attributesOfItem(atPath: b.path),
              let sizeX = x[.size] as? NSNumber, let sizeY = y[.size] as? NSNumber,
              let timeX = x[.modificationDate] as? Date, let timeY = y[.modificationDate] as? Date
        else { return false }
        return sizeX == sizeY
            && Int(timeX.timeIntervalSince1970.rounded(.down)) == Int(timeY.timeIntervalSince1970.rounded(.down))
    }

    /// Copy next to the target, then rename over it: Desktop never reads a half-written record.
    private static func copyAtomically(_ source: URL, to target: URL) throws {
        let fm = FileManager.default
        let temp = target.deletingLastPathComponent()
            .appendingPathComponent(target.lastPathComponent + ".headroom-sync.tmp")
        try? fm.removeItem(at: temp)
        try fm.copyItem(at: source, to: temp)
        if let modified = try fm.attributesOfItem(atPath: source.path)[.modificationDate] {
            try fm.setAttributes([.modificationDate: modified], ofItemAtPath: temp.path)
        }
        guard rename(temp.path, target.path) == 0 else {
            let code = errno
            try? fm.removeItem(at: temp)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }

    private static let indexName = "archived-sessions.idx"

    private static func readIndex(_ dir: URL) -> Set<String> {
        let list = readObject(dir.appendingPathComponent(indexName))?["archived"] as? [Any] ?? []
        return Set(list.compactMap { $0 as? String })
    }

    private static func writeIndex(_ dir: URL, _ ids: Set<String>) {
        let url = dir.appendingPathComponent(indexName)
        guard !ids.isEmpty else {
            try? FileManager.default.removeItem(at: url)    // Desktop removes it too when nothing is archived
            return
        }
        let body: [String: Any] = ["v": 1, "archived": ids.sorted()]
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
