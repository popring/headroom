import Foundation

/// Claude Desktop's own state on disk: which team (org) the app is on right now.
///
/// Desktop keeps it as plain JSON — `config.json` → `lastActiveOrgUuid`, rewritten when
/// you switch teams in the app — so the current value is always readable, including
/// right after launch. The same file holds Desktop's encrypted token cache; only the
/// two uuids below are ever taken out of it.
enum DesktopApp {
    static let dataDir = AppHome.url
        .appendingPathComponent("Library/Application Support/Claude")

    static let configFile = dataDir.appendingPathComponent("config.json")

    struct State {
        /// The team Desktop is on.
        let orgUuid: String
        /// The signed-in account; Desktop files its session records under it.
        let accountUuid: String?
    }

    /// nil when Desktop isn't installed, was never signed in, or the file is mid-write.
    static func state() -> State? {
        guard let data = try? Data(contentsOf: configFile),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let org = root["lastActiveOrgUuid"] as? String, !org.isEmpty
        else { return nil }
        return State(orgUuid: org, accountUuid: root["lastKnownAccountUuid"] as? String)
    }
}
