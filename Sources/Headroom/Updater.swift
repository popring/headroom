import AppKit

/// Finds a newer Headroom on GitHub Releases and installs it on request.
///
/// Checking is automatic (shortly after launch, then once a day; `checkUpdates` in
/// config.json turns it off) and only reads the public release list. Installing is one
/// click but never silent: a new build is a new app to macOS, so the keychain and
/// Accessibility permissions have to be given again (`DesktopSetup` walks through that
/// on the next launch) — something the user should be there for.
///
/// `HEADROOM_UPDATE_FEED` points the check at another release JSON (a `file://` one for
/// testing the whole install without publishing anything).
enum Updater {
    struct Release: Equatable {
        let version: String
        let notes: String
        let zip: URL
        let page: URL
    }

    private static let feed = URL(string: ProcessInfo.processInfo.environment["HEADROOM_UPDATE_FEED"]
        ?? "https://api.github.com/repos/popring/headroom/releases/latest")!
    private static let interval: TimeInterval = 24 * 3600

    /// The newer release found by the last check; main thread.
    private(set) static var available: Release?
    private static var timer: Timer?

    /// Starts the daily check; `found` runs on the main thread when a newer release shows up.
    static func start(found: @escaping (Release) -> Void) {
        guard timer == nil, AppInfo.version != "dev" else { return }
        let tick = {
            guard Settings.shared.checkUpdates else { return }
            check { result in
                if case .success(let release?) = result { found(release) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: tick)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in tick() }
    }

    /// One check. `.success(nil)` = up to date. Completion on the main thread.
    static func check(completion: @escaping (Result<Release?, UpdateError>) -> Void) {
        var request = URLRequest(url: feed, timeoutInterval: 20)
        request.setValue("Headroom/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let result: Result<Release?, UpdateError>
            if let error {
                result = .failure(UpdateError(error.localizedDescription))
            } else if let status = (response as? HTTPURLResponse)?.statusCode, status != 200, feed.scheme != "file" {
                result = .failure(UpdateError("GitHub HTTP \(status)"))
            } else if let release = data.flatMap(parse) {
                result = .success(isNewer(release.version, than: AppInfo.version) ? release : nil)
            } else {
                result = .failure(UpdateError(L("看不懂发版信息", "unrecognized release info")))
            }
            DispatchQueue.main.async {
                if case .success(let release) = result { available = release }
                completion(result)
            }
        }.resume()
    }

    private static func parse(_ data: Data) -> Release? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = root["tag_name"] as? String,
              let assets = root["assets"] as? [[String: Any]],
              let zip = assets.compactMap({ $0["browser_download_url"] as? String })
                .first(where: { $0.hasSuffix("-macos.zip") }).flatMap(URL.init(string:))
        else { return nil }
        let page = (root["html_url"] as? String).flatMap(URL.init(string:))
            ?? URL(string: "https://github.com/popring/headroom/releases")!
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return Release(version: version, notes: root["body"] as? String ?? "", zip: zip, page: page)
    }

    /// Numeric, part by part: 0.10.0 > 0.9.1.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    struct UpdateError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    // MARK: - Install

    /// Downloads, checks and swaps in the new app. **Blocking**; off the main thread.
    /// On success the app on disk is the new one; `relaunch()` starts it.
    static func install(_ release: Release) -> Result<Void, UpdateError> {
        let fm = FileManager.default
        let target = Bundle.main.bundleURL
        guard target.pathExtension == "app" else { return .failure(UpdateError(L("不是从 .app 运行的", "not running from an .app"))) }
        guard fm.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
            return .failure(UpdateError(L("没有权限写 \(target.deletingLastPathComponent().path)，请手动下载替换",
                                          "can't write to \(target.deletingLastPathComponent().path); download and replace it by hand")))
        }
        let work = fm.temporaryDirectory.appendingPathComponent("headroom-update-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }
        do { try fm.createDirectory(at: work, withIntermediateDirectories: true) } catch {
            return .failure(UpdateError(error.localizedDescription))
        }

        // 1. Download.
        let zip = work.appendingPathComponent("update.zip")
        var downloadError: String?
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.downloadTask(with: release.zip) { file, response, error in
            if let error { downloadError = error.localizedDescription }
            else if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { downloadError = "HTTP \(status)" }
            else if let file { do { try fm.moveItem(at: file, to: zip) } catch { downloadError = error.localizedDescription } }
            done.signal()
        }.resume()
        guard done.wait(timeout: .now() + 300) == .success else { return .failure(UpdateError(L("下载超时", "download timed out"))) }
        if let downloadError { return .failure(UpdateError(L("下载失败：", "download failed: ") + downloadError)) }

        // 2. Unpack (ditto keeps the bundle and its signature intact).
        let unpacked = work.appendingPathComponent("unpacked")
        guard CLI.run(["/usr/bin/ditto", "-x", "-k", zip.path, unpacked.path], timeout: 120) else {
            return .failure(UpdateError(L("解压失败", "couldn't unpack")))
        }
        let candidates = (fm.enumerator(at: unpacked, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "app" && $0.lastPathComponent == target.lastPathComponent }
        guard let newApp = candidates.first else {
            return .failure(UpdateError(L("压缩包里没有 \(target.lastPathComponent)", "no \(target.lastPathComponent) in the archive")))
        }

        // 3. It must be this app, the announced version, with its signature intact.
        let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else {
            return .failure(UpdateError(L("下载的不是 Headroom（bundle id 不对）", "the download isn't Headroom (bundle id differs)")))
        }
        guard info?["CFBundleShortVersionString"] as? String == release.version else {
            return .failure(UpdateError(L("下载的版本号和发版信息对不上", "the download's version doesn't match the release")))
        }
        guard CLI.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", newApp.path], timeout: 60) else {
            return .failure(UpdateError(L("新版本的签名校验没通过", "the new version's signature didn't verify")))
        }

        // 4. Swap in place; the running copy keeps working until it quits.
        do {
            _ = try fm.replaceItemAt(target, withItemAt: newApp)
        } catch {
            return .failure(UpdateError(L("替换失败：", "couldn't replace the app: ") + error.localizedDescription))
        }
        _ = CLI.run(["/usr/bin/xattr", "-dr", "com.apple.quarantine", target.path], timeout: 30)
        return .success(())
    }

    /// Quits and starts the app on disk (the freshly installed one).
    static func relaunch() {
        let path = Bundle.main.bundlePath.replacingOccurrences(of: "'", with: "'\\''")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 1; /usr/bin/open '\(path)'"]
        try? proc.run()
        NSApp.terminate(nil)
    }
}
