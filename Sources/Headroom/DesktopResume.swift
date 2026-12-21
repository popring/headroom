import AppKit

/// Picks up the Code sessions a team switch stopped.
///
/// Desktop stops every session with a running turn when its team changes. The reliable
/// way to start one again is Desktop's own "send a message to another session" tool,
/// which only a Claude session inside Desktop can call. So Headroom opens one new Code
/// session (`claude://code/new?q=…`, which fills in the prompt as a draft), presses
/// Return to send it, and that session messages each stopped session to carry on.
enum DesktopResume {

    /// kVK_Return.
    private static let returnKey: CGKeyCode = 36

    enum Outcome: Equatable {
        case nothingToResume
        /// The helper session took the request; `sessions` were handed to it.
        case handedOff(sessions: [String], helper: String)
        case failed(String)
    }

    /// Hands the sessions a switch stopped to a helper session. **Blocks** for up to
    /// about half a minute — call it off the main thread, after the switch.
    static func resume(stoppedSince: Date, from: String, to: String) -> Outcome {
        // Desktop logs the teardown as it reloads; give it a moment to land.
        Thread.sleep(forTimeInterval: 3)
        let stopped = DesktopLog.interruptedSessions(since: stoppedSince)
        guard !stopped.isEmpty else { return .nothingToResume }
        guard DesktopSwitch.mayPostKeys else {
            return .failed(L("Headroom 没被允许控制电脑，没法发出续接请求", "Headroom isn't allowed to control the computer, so it can't send the resume request"))
        }
        guard let claude = NSRunningApplication.runningApplications(withBundleIdentifier: DesktopSwitch.bundleID).first
        else { return .failed(L("桌面端没开", "Claude Desktop isn't running")) }

        var parts = URLComponents()
        parts.scheme = "claude"
        parts.host = "code"
        parts.path = "/new"
        parts.queryItems = [URLQueryItem(name: "q", value: prompt(for: stopped, from: from, to: to))]
        guard let url = parts.url else { return .failed("bad url") }

        let previous = DesktopSwitch.onMain { NSWorkspace.shared.frontmostApplication }
        defer { if let previous, previous.bundleIdentifier != DesktopSwitch.bundleID { DesktopSwitch.bringForward(previous) } }

        // The helper is the session the log has never mentioned before.
        let known = DesktopLog.knownSessions()
        let opened = Date()
        DesktopSwitch.onMain { _ = NSWorkspace.shared.open(url) }
        // The draft opens with its composer focused; Return sends it. Try twice in case
        // the first press lands before the composer is ready.
        for attempt in 1...2 {
            Thread.sleep(forTimeInterval: attempt == 1 ? 3 : 2)
            DesktopSwitch.bringForward(claude)
            Thread.sleep(forTimeInterval: 0.4)
            DesktopSwitch.pressKey(returnKey, to: claude.processIdentifier)
            var helper: String?
            if DesktopSwitch.waitUntil(timeout: 10, {
                helper = DesktopLog.turnStarted(since: opened, excluding: known)
                return helper != nil
            }), let helper {
                return .handedOff(sessions: stopped, helper: helper)
            }
        }
        return .failed(L("打开了续接会话，但按回车没发出去（草稿还留在桌面端里）",
                         "opened the resume session, but Return didn't send it (the draft is still in Desktop)"))
    }

    /// Switch, then hand whatever the switch stopped to a helper session. The one path
    /// for a menu click, auto-switch and `--desktop-switch`. Blocking, off the main thread.
    static func switchAndResume(org: String, fromName: String, toName: String)
        -> (switched: DesktopSwitch.Outcome, resumed: Outcome?) {
        let started = Date()
        let outcome = DesktopSwitch.switchTo(org: org)
        guard case .switched = outcome else { return (outcome, nil) }
        return (outcome, resume(stoppedSince: started, from: fromName, to: toName))
    }

    /// One line for a notification or the terminal.
    static func describe(_ outcome: Outcome) -> String {
        switch outcome {
        case .nothingToResume:
            return L("没有任务被打断", "no running task was stopped")
        case .handedOff(let sessions, _):
            return L("\(sessions.count) 个被打断的会话已交给续接会话继续", "\(sessions.count) stopped session(s) handed to a resume session")
        case .failed(let why):
            return L("自动续接失败：", "couldn't resume: ") + why
        }
    }

    /// What the helper session is asked to do. Plain and closed-ended: it sends, reports
    /// and stops, so it costs one short turn.
    static func prompt(for sessions: [String], from: String, to: String) -> String {
        let list = sessions.joined(separator: "\n")
        return """
        [Headroom 自动续接] Headroom 刚把 Claude 桌面端从 team \(from) 切到了 \(to)（\(from) 额度快满）。\
        桌面端切 team 时停掉了下面这些正在跑任务的 Code 会话：

        \(list)

        请对上面每个会话各调用一次 send_message（session_id 就用这个 id），消息内容原样用这一句：
        「刚才 Headroom 自动切换了 Claude 桌面端的 team，你正在做的任务被打断了。请先确认中断前做到哪一步，然后从那里继续。」

        全部发完后，用一行报告每个会话的送达结果（delivered / queued / unconfirmed / 失败原因），然后结束，不要做别的事。
        """
    }
}
