import CommonCrypto
import Foundation
import Security
import SQLite3

/// Claude Desktop's claude.ai sign-in, read from its own cookie store.
///
/// One `sessionKey` cookie covers every team the account belongs to, which is how
/// Headroom lists exactly Desktop's teams and their usage without cswap or a separate
/// login per team. Desktop is an Electron app: its cookies are encrypted the Chromium
/// way, with a key kept in the login keychain as "Claude Safe Storage". Reading that
/// item asks the user once ("Always Allow"); a rebuilt Headroom is a new app to macOS
/// and asks again.
///
/// Background reads never show that dialog: they fail with `.needsPermission` instead,
/// and the menu / Settings offer an "Allow…" button that calls `authorize()`. A dialog
/// popping up on its own, every refresh, is what this rules out.
///
/// The key and the cookie stay in memory; nothing is written to disk, and the cookie
/// is only ever sent to claude.ai to read usage.
enum DesktopCookie {
    static let cookieFile = DesktopApp.dataDir.appendingPathComponent("Cookies")

    enum Failure: Error, Equatable {
        /// Not allowed yet (or a rebuild dropped the allowance); only `authorize()` asks.
        case needsPermission
        case notSignedIn
        /// The keychain refused: denied, or no such item.
        case keychain(OSStatus)
        case unreadable(String)

        var message: String {
            switch self {
            case .needsPermission:
                return L("需要允许 Headroom 读取桌面端登录（菜单里点「允许」）", "Headroom needs permission to read Desktop's sign-in (choose Allow… in the menu)")
            case .notSignedIn:
                return L("桌面端没登录 claude.ai", "Claude Desktop isn't signed in to claude.ai")
            case .keychain(let status):
                return status == errSecUserCanceled || status == errSecAuthFailed
                    ? L("没允许 Headroom 读「Claude Safe Storage」（钥匙串）", "Headroom wasn't allowed to read \"Claude Safe Storage\" (keychain)")
                    : L("读不到钥匙串里的「Claude Safe Storage」（\(status)）", "can't read \"Claude Safe Storage\" from the keychain (\(status))")
            case .unreadable(let why):
                return L("读不懂桌面端的 cookie：", "can't read Desktop's cookie: ") + why
            }
        }
    }

    private static let lock = NSLock()
    /// Derived once per run, so the keychain is asked once per run at most.
    private static var aesKey: Data?

    /// Whether the keychain key can be read without asking. Cheap once allowed.
    static var isAllowed: Bool {
        if case .success = storageKey(interactive: false) { return true }
        return false
    }

    /// Asks macOS (its own dialog, "Always Allow" recommended), then checks the cookie.
    /// Only on an explicit click. Blocking; off the main thread.
    static func authorize() -> Result<Void, Failure> {
        sessionKey(interactive: true).map { _ in () }
    }

    /// The current `sessionKey`. Blocking; off the main thread. `interactive: false`
    /// (every background refresh) never shows a dialog.
    static func sessionKey(interactive: Bool = false) -> Result<String, Failure> {
        let encrypted: Data
        switch readEncryptedCookie(name: "sessionKey") {
        case .success(let value): encrypted = value
        case .failure(let failure): return .failure(failure)
        }
        let key: Data
        switch storageKey(interactive: interactive) {
        case .success(let value): key = value
        case .failure(let failure): return .failure(failure)
        }
        guard encrypted.starts(with: Data("v10".utf8)) else { return .failure(.unreadable("not v10")) }
        guard var plain = decrypt(encrypted.dropFirst(3), key: key) else { return .failure(.unreadable("decrypt")) }
        // Cookie store version 24 and later put SHA-256(host) in front of the value.
        var hostHash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        let host = Data(".claude.ai".utf8)
        host.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(host.count), &hostHash) }
        if plain.starts(with: hostHash) { plain = plain.dropFirst(hostHash.count) }
        guard let value = String(data: plain, encoding: .utf8), !value.isEmpty else {
            return .failure(.unreadable("value"))
        }
        return .success(value)
    }

    // MARK: - Keychain

    private static func storageKey(interactive: Bool) -> Result<Data, Failure> {
        lock.lock(); defer { lock.unlock() }
        if let aesKey { return .success(aesKey) }
        // The keychain's own "allow access" dialog belongs to the legacy ACL, which only
        // this switch keeps quiet (process-wide, hence under the lock).
        if !interactive { SecKeychainSetUserInteractionAllowed(false) }
        defer { if !interactive { SecKeychainSetUserInteractionAllowed(true) } }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Safe Storage",
            kSecAttrAccount as String: "Claude Key",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecInteractionNotAllowed || (!interactive && status == errSecAuthFailed) {
            return .failure(.needsPermission)
        }
        guard status == errSecSuccess, let password = item as? Data else { return .failure(.keychain(status)) }
        // Chromium on macOS: PBKDF2-SHA1, salt "saltysalt", 1003 rounds, 16-byte key.
        var derived = Data(count: kCCKeySizeAES128)
        let salt = Data("saltysalt".utf8)
        let rc = derived.withUnsafeMutableBytes { out in
            password.withUnsafeBytes { pw in
                salt.withUnsafeBytes { s in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         pw.bindMemory(to: Int8.self).baseAddress, password.count,
                                         s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                         out.bindMemory(to: UInt8.self).baseAddress, kCCKeySizeAES128)
                }
            }
        }
        guard rc == kCCSuccess else { return .failure(.unreadable("pbkdf2")) }
        aesKey = derived
        return .success(derived)
    }

    /// AES-128-CBC, IV of 16 spaces, PKCS#7.
    private static func decrypt(_ cipher: Data, key: Data) -> Data? {
        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var out = Data(count: cipher.count + kCCBlockSizeAES128)
        var written = 0
        let capacity = out.count
        let rc = out.withUnsafeMutableBytes { o in
            cipher.withUnsafeBytes { c in
                key.withUnsafeBytes { k in
                    iv.withUnsafeBytes { v in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                k.baseAddress, key.count, v.baseAddress,
                                c.baseAddress, cipher.count, o.baseAddress, capacity, &written)
                    }
                }
            }
        }
        guard rc == kCCSuccess else { return nil }
        return out.prefix(written)
    }

    // MARK: - Cookie store

    /// Reads a copy, so Desktop's own lock on the live file never gets in the way.
    private static func readEncryptedCookie(name: String) -> Result<Data, Failure> {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("headroom-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.copyItem(at: cookieFile, to: dir.appendingPathComponent("Cookies"))
            let journal = URL(fileURLWithPath: cookieFile.path + "-journal")
            if fm.fileExists(atPath: journal.path) {
                try? fm.copyItem(at: journal, to: dir.appendingPathComponent("Cookies-journal"))
            }
        } catch {
            return .failure(.unreadable(error.localizedDescription))
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(dir.appendingPathComponent("Cookies").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK
        else { return .failure(.unreadable("sqlite open")) }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = "SELECT encrypted_value FROM cookies WHERE host_key = '.claude.ai' AND name = ? ORDER BY expires_utc DESC LIMIT 1"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return .failure(.unreadable("sqlite prepare")) }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, name, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else {
            return .failure(.notSignedIn)
        }
        return .success(Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0))))
    }
}
