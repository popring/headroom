import AppKit
import ApplicationServices

/// Picks up the Code sessions a team switch stopped.
///
/// Desktop stops every session with a running turn when its team changes. The reliable
/// way to start one again is Desktop's own "send a message to another session" tool,
/// which only a Claude session inside Desktop can call. So Headroom opens one new Code
/// session (`claude://code/new?q=…`, which fills in the prompt as a draft), presses the
/// Send button beside that draft, and that session messages each stopped session to
/// carry on.
///
/// No keystroke is sent blind: a Return lands wherever focus is, and has confirmed a
/// stray "Switch organization?" before. Send is pressed only in the composer that holds
/// `marker`, so a draft the user moved away from is never confused with another one.
enum DesktopResume {

    /// First words of the request; how its composer is told apart from any other.
    static let marker = "[Headroom 自动续接]"
    private static let sendLabels: Set<String> = ["send", "send message", "发送", "發送", "送出"]

    /// One switch at a time: a second click while one runs would press keys into the
    /// middle of it.
    private static let gate = NSLock()
    private static var running = false
    static var isRunning: Bool { gate.lock(); defer { gate.unlock() }; return running }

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
        // Open the draft, find its composer and press Send beside it. If the draft isn't
        // on screen (the user went to another session meanwhile), open it again.
        for _ in 1...3 {
            DesktopSwitch.onMain { _ = NSWorkspace.shared.open(url) }
            // Send button first; failing that, Return — but only while the focused field
            // is this very draft, so the key can't land anywhere else.
            var send: AXUIElement?
            var draftFocused = false
            guard DesktopSwitch.waitUntil(timeout: 12, {
                send = sendButton(in: claude.processIdentifier)
                draftFocused = send == nil && focusedFieldHoldsDraft(in: claude.processIdentifier)
                return send != nil || draftFocused
            }) else { continue }
            if let send {
                AXUIElementPerformAction(send, kAXPressAction as CFString)
            } else {
                DesktopSwitch.bringForward(claude)
                Thread.sleep(forTimeInterval: 0.3)
                guard focusedFieldHoldsDraft(in: claude.processIdentifier) else { continue }
                DesktopSwitch.pressKey(returnKey, to: claude.processIdentifier)
            }
            var helper: String?
            if DesktopSwitch.waitUntil(timeout: 15, {
                helper = DesktopLog.turnStarted(since: opened, excluding: known)
                return helper != nil
            }), let helper {
                return .handedOff(sessions: stopped, helper: helper)
            }
        }
        return .failed(L("打开了续接会话，但没能把它发出去（草稿还留在桌面端里，可以手动发送）",
                         "opened the resume session but couldn't send it (the draft is still in Desktop; send it by hand)"))
    }

    /// kVK_Return.
    private static let returnKey: CGKeyCode = 36

    /// Whether the field with keyboard focus in Desktop is the resume draft.
    static func focusedFieldHoldsDraft(in pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return false }
        return string(element as! AXUIElement, kAXValueAttribute)?.contains(marker) == true
    }

    /// The Send button belonging to the composer that holds `marker`: found by walking
    /// up from that composer, so another session's Send is never pressed.
    static func sendButton(in pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard let composer = find(in: app, limit: 40_000, where: { element in
            let role = string(element, kAXRoleAttribute)
            guard role == kAXTextAreaRole as String || role == kAXTextFieldRole as String else { return false }
            return string(element, kAXValueAttribute)?.contains(marker) == true
        }) else { return nil }
        var node = composer
        for _ in 0..<10 {
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parent) == .success,
                  let up = parent else { return nil }
            node = up as! AXUIElement
            if let button = find(in: node, limit: 3_000, where: { element in
                guard string(element, kAXRoleAttribute) == kAXButtonRole as String else { return false }
                let label = [kAXTitleAttribute, kAXDescriptionAttribute]
                    .compactMap { string(element, $0)?.lowercased().trimmingCharacters(in: .whitespaces) }
                return label.contains(where: sendLabels.contains) && enabled(element)
            }) { return button }
        }
        return nil
    }

    private static func find(in root: AXUIElement, limit: Int, where match: (AXUIElement) -> Bool) -> AXUIElement? {
        var queue = [root]
        var seen = 0
        while !queue.isEmpty, seen < limit {
            let element = queue.removeFirst()
            seen += 1
            if match(element) { return element }
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
               let children = value as? [AXUIElement] { queue.append(contentsOf: children) }
        }
        return nil
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func enabled(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &value) == .success else { return true }
        return (value as? Bool) ?? true
    }

    /// Switch, then hand whatever the switch stopped to a helper session. The one path
    /// for a menu click, auto-switch and `--desktop-switch`. Blocking, off the main thread.
    static func switchAndResume(org: String, fromName: String, toName: String)
        -> (switched: DesktopSwitch.Outcome, resumed: Outcome?) {
        gate.lock()
        guard !running else {
            gate.unlock()
            return (.failed(L("上一次切换还没做完", "the previous switch is still running")), nil)
        }
        running = true
        gate.unlock()
        defer { gate.lock(); running = false; gate.unlock() }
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
    /// and archives itself, so it costs one short turn and leaves nothing in the sidebar.
    /// Desktop's archive tool only acts on an explicit user request, hence the wording.
    static func prompt(for sessions: [String], from: String, to: String) -> String {
        let list = sessions.joined(separator: "\n")
        return """
        \(marker) Headroom 刚把 Claude 桌面端从 team \(from) 切到了 \(to)（\(from) 额度快满）。\
        桌面端切 team 时停掉了下面这些正在跑任务的 Code 会话：

        \(list)

        请对上面每个会话各调用一次 send_message（session_id 就用这个 id），消息内容原样用这一句：
        「刚才 Headroom 自动切换了 Claude 桌面端的 team，你正在做的任务被打断了。请先确认中断前做到哪一步，然后从那里继续。」

        全部发完后，用一行报告每个会话的送达结果（delivered / queued / unconfirmed / 失败原因）。\
        报告写完后，调用 archive_session（session_id 用 "self"）归档本会话。我在这里明确要求归档本会话，不用再问我。\
        除此之外不要做别的事。
        """
    }
}
